// Engine adaptation layer: Horizon iOS engine glue carried over from the NCLR reference build.
// Horizon engine and this adaptation layer are distributed under LGPL-3.0-or-later.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import "NCLRTouchpad.h"
#import "NCLRResourceDownloader.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreHaptics/CoreHaptics.h>
#import <CoreMotion/CoreMotion.h>
#import <CoreImage/CoreImage.h>
#import <GameController/GameController.h>
#import <SceneKit/SceneKit.h>
#import <objc/runtime.h>
#import <Security/Security.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <SafariServices/SafariServices.h>
#import <QuartzCore/QuartzCore.h>
#import <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <math.h>
#include <stdint.h>
#include <limits.h>
#include <execinfo.h>
#include <signal.h>

// Older cached engines can still launch without the Direct Multiplayer UI.
extern void nclr_direct_install(void (*callback)(uint32_t, bool)) __attribute__((weak_import));
extern void nclr_direct_background(void) __attribute__((weak_import));

static void NCLRInviteAction(uint32_t number, bool share) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *code = [NSString stringWithFormat:@"%06u", (unsigned)number];
        if (!share) {
            UIPasteboard.generalPasteboard.string = code;
            return;
        }
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class] ||
                scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (!window.isKeyWindow || !window.rootViewController) continue;
                UIViewController *vc = window.rootViewController;
                while (vc.presentedViewController) vc = vc.presentedViewController;
                UIActivityViewController *sheet = [[UIActivityViewController alloc]
                    initWithActivityItems:@[code] applicationActivities:nil];
                sheet.popoverPresentationController.sourceView = vc.view;
                sheet.popoverPresentationController.sourceRect = CGRectMake(
                    CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
                [vc presentViewController:sheet animated:YES completion:nil];
                return;
            }
        }
    });
}

extern int horizon_ios_run(const char *resources, const char *game_dir);
extern void horizon_ios_add_motion(double dx, double dy);
extern void horizon_ios_set_hardware_input(int attached, int mouse);
extern void horizon_ios_set_keyboard_connected(int connected);
extern void horizon_ios_set_indirect_pointer_as_mouse(int enabled);
extern int horizon_ios_pointer_hidden(void);
extern int horizon_ios_menu_open(void);
extern void horizon_ios_hardware_key(uint16_t usage, int pressed, int repeat, uint8_t modifiers);
extern void horizon_ios_hardware_mouse_motion(double dx, double dy, double x, double y);
extern void horizon_ios_hardware_mouse_delta(double dx, double dy);
extern void horizon_ios_hardware_mouse_position(double x, double y);
extern void horizon_ios_set_locked_mouse_cursor(int locked);
extern void horizon_ios_hardware_mouse_button(int button, int pressed);
extern void horizon_ios_hardware_mouse_scroll(double dx, double dy);
extern void horizon_ios_gamepad_state(uint32_t buttons, float left_x, float left_y,
                                      float right_x, float right_y, float left_trigger,
                                      float right_trigger);
extern void horizon_ios_gamepad_device(int family);
extern unsigned long long horizon_ios_take_rumble(void);
extern void horizon_ios_set_touch_option(int option, double value);
extern void horizon_ios_set_virtual_mouse_speed(double speed);
extern uint32_t horizon_ios_take_touch_haptic(void);
extern void horizon_ios_audio_output_changed(void);
extern void horizon_ios_text_commit(const char *text);
extern void horizon_ios_set_text_input_hooks(void (*begin)(void), void (*end)(void));
extern void horizon_ios_touch(uint64_t touch_id, int phase, double x, double y);
extern void horizon_ios_set_virtual_mouse(int active);
extern void horizon_ios_set_virtual_mouse_mode(int enabled);

static BOOL NCLRPointerLockWanted = NO;
static BOOL NCLRHardwareGameActive = NO;
static NSUInteger NCLRLegacyUIKitDispatchDepth = 0;

@protocol NCLRGamePointerLock
- (void)nclrSetPointerLockWanted:(BOOL)wanted;
@end

@interface NCLRTouchOverlayController : UIViewController
@end

@implementation NCLRTouchOverlayController
- (BOOL)prefersPointerLocked {
    return NCLRPointerLockWanted;
}
@end

@class NCLRResourcePreparer;
static NSString *const NCLRPrepareProgressNotification = @"NCLRPrepareProgress";
static NSString *const NCLRPrepareFinishedNotification = @"NCLRPrepareFinished";
static NSString *const NCLRAvatarUpdatedNotification = @"NCLRAvatarUpdated";
static NSString *const NCLRAuthSessionChangedNotification = @"NCLRAuthSessionChanged";

static UIVisualEffectView *NCLRAddBlur(UIView *view, BOOL dark) {
    UIBlurEffectStyle style = dark ? UIBlurEffectStyleSystemUltraThinMaterialDark
                                   : UIBlurEffectStyleSystemUltraThinMaterialLight;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:style]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.userInteractionEnabled = NO;
    [view insertSubview:blur atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [blur.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
        [blur.topAnchor constraintEqualToAnchor:view.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
    ]];
    return blur;
}

@interface NCLRResourcePreparer : NSObject
+ (instancetype)shared;
- (void)prepareWithProgress:(void (^)(NSString *line))progress
                 completion:(void (^)(NSString *error))completion;
@property (nonatomic, copy) NSString *lastLine;
@property (nonatomic, assign) float progressValue;
@property (nonatomic, assign) BOOL preparing;
@property (atomic, assign) BOOL cancelRequested;
@property (nonatomic, assign) BOOL cancellable;
@property (atomic, strong) NCLRResourceDownloader *downloader;
- (void)cancel;
@end

/// Called from the Rust assembler once per generated table, so the launcher
/// shows real progress while the phone builds the resource tree.
void NCLRAssemblyProgress(int done, int total) {
    if (total <= 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NCLRResourcePreparer *preparer = NCLRResourcePreparer.shared;
        NSString *line = [NSString stringWithFormat:@"生成资源表 %d/%d…", done, total];
        preparer.lastLine = line;
        preparer.progressValue = 0.90f + 0.06f * ((float)done / (float)total);
        [[NSNotificationCenter defaultCenter] postNotificationName:NCLRPrepareProgressNotification
                                                            object:preparer
                                                          userInfo:@{@"line": line}];
    });
}
extern const char *horizon_ios_assemble_from_jar(const char *client_jar, const char *index,
                                                 const char *store, const char *out);


static NSString *const kNCLRService = @"dev.zrxmaxlnx.nclr.launcher";
static NSString *const kNCLRAccount = @"minecraft-access-token";
static NSString *const kNCLRClientKey = @"NCLRMicrosoftClientID";
static NSString *const kNCLRDefaultClientID = @"da723f82-1e03-48ef-b3ae-313b2e4c34ca";
static NSString *const kNCLRAccountNameKey = @"NCLRAccountName";
static NSString *const kNCLRAccountUUIDKey = @"NCLRAccountUUID";
static const NSInteger NCLRDownloadPage = 5;
static const NSInteger NCLRAccountPage = 8;

static BOOL NCLRIsValidPlayerName(NSString *name) {
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"] invertedSet];
    return name.length > 0 && name.length <= 16 && [name rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

static NSString *NCLRString(id value);
static NSString *NCLRDocuments(void);

static BOOL NCLRRequiresMicrosoftAccount(void) {
    NSString *path = [NCLRDocuments() stringByAppendingPathComponent:@"account-settings.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data && ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [@"{\n  \"必须使用正版账户\": true\n}\n" writeToFile:path atomically:YES
                                            encoding:NSUTF8StringEncoding error:nil];
        return YES;
    }
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    id value = [json isKindOfClass:NSDictionary.class] ? json[@"必须使用正版账户"] : nil;
    return value != (__bridge id)kCFBooleanFalse;
}

/// Offline accounts live beside the game as one JSON file each in Documents/account.
static NSString *NCLROfflineDirectory(void) {
    return [NCLRDocuments() stringByAppendingPathComponent:@"account"];
}

static NSString *NCLROfflineUUID(NSString *name) {
    NSString *seed = [@"OfflinePlayer:" stringByAppendingString:name];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(seed.UTF8String, (CC_LONG)strlen(seed.UTF8String), digest);
    digest[6] = (unsigned char)((digest[6] & 0x0F) | 0x30);
    digest[8] = (unsigned char)((digest[8] & 0x3F) | 0x80);
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int index = 0; index < CC_MD5_DIGEST_LENGTH; index++) {
        [hex appendFormat:@"%02x", digest[index]];
    }
    return hex;
}

static NSString *NCLROfflineSkinPath(NSDictionary *profile) {
    NSString *skin = NCLRString(profile[@"skin"]);
    return skin.length ? skin : [NSBundle.mainBundle pathForResource:@"NCLRDefaultSteve" ofType:@"png"];
}

static NSString *NCLROfflinePath(NSString *directory, id value) {
    NSString *name = NCLRString(value);
    if (name.length == 0) return nil;
    BOOL absolute = [name hasPrefix:@"/"] || [name containsString:@":"];
    NSString *path = absolute ? name : [directory stringByAppendingPathComponent:name];
    return [NSFileManager.defaultManager fileExistsAtPath:path] ? path : nil;
}

static NSArray<NSDictionary *> *NCLROfflineProfiles(void) {
    NSString *directory = NCLROfflineDirectory();
    NSMutableArray<NSDictionary *> *profiles = [NSMutableArray array];
    NSCharacterSet *hexSet = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]
                                sortedArrayUsingSelector:@selector(compare:)]) {
        if (![name.pathExtension.lowercaseString isEqualToString:@"json"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSData *data = [NSData dataWithContentsOfFile:path];
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) continue;
        NSString *player = [NCLRString(json[@"name"])
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!NCLRIsValidPlayerName(player)) continue;
        NSString *uuid = [[NCLRString(json[@"uuid"]) stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
        if (uuid.length != 32 || [uuid rangeOfCharacterFromSet:hexSet].location != NSNotFound) {
            uuid = NCLROfflineUUID(player);
        }
        id active = json[@"active"];
        id slim = json[@"slim"];
        [profiles addObject:@{
            @"name": player,
            @"uuid": uuid,
            @"file": name,
            @"active": @([active respondsToSelector:@selector(boolValue)] && [active boolValue]),
            @"skin": NCLROfflinePath(directory, json[@"skin"]) ?: @"",
            @"cape": NCLROfflinePath(directory, json[@"cape"]) ?: @"",
            @"slim": @([slim respondsToSelector:@selector(boolValue)] && [slim boolValue]),
        }];
    }
    return profiles;
}

/// The profile marked `"active": true`, else the first file by name.
static NSDictionary *NCLRActiveOfflineProfile(void) {
    NSArray<NSDictionary *> *profiles = NCLROfflineProfiles();
    for (NSDictionary *profile in profiles) {
        if ([profile[@"active"] boolValue]) return profile;
    }
    return profiles.firstObject;
}

@class NCLRRootController;
typedef NS_ENUM(NSInteger, NCLRThemeMode) {
    NCLRThemeModeSystem = 0,
    NCLRThemeModeDark = 1,
    NCLRThemeModeLight = 2,
};

static BOOL NCLRDarkMode = YES;
static NCLRThemeMode NCLRThemeModeValue = NCLRThemeModeSystem;
static NSString *const kNCLRThemeKey = @"NCLRThemeDark";
static NSString *const kNCLRThemeModeKey = @"NCLRThemeMode";
static NSString *const kNCLRResourceMirrorKey = @"NCLRResourceUseBMCLAPI";
static NSString *const kNCLRResourceConcurrencyKey = @"NCLRResourceDownloadConcurrency";
static NSString *const kNCLRPageTransitionBlurKey = @"NCLRPageTransitionBlurEnabled";
static NSString *const NCLRPageTransitionBlurPreferenceChangedNotification =
    @"NCLRPageTransitionBlurPreferenceChanged";

static BOOL NCLRPageTransitionBlurEnabled(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *saved = [defaults objectForKey:kNCLRPageTransitionBlurKey];
    return saved == nil ? NO : saved.boolValue;
}

static NSInteger NCLRResourceDownloadConcurrency(void) {
    NSInteger value = [[NSUserDefaults standardUserDefaults] integerForKey:kNCLRResourceConcurrencyKey];
    return (value >= 1 && value <= 64) ? value : 8;
}

static void NCLRThemeResolveFromTraitCollection(UITraitCollection *traitCollection) {
    if (NCLRThemeModeValue == NCLRThemeModeDark) {
        NCLRDarkMode = YES;
    } else if (NCLRThemeModeValue == NCLRThemeModeLight) {
        NCLRDarkMode = NO;
    } else {
        UIUserInterfaceStyle style = traitCollection.userInterfaceStyle;
        if (style == UIUserInterfaceStyleUnspecified) {
            style = UITraitCollection.currentTraitCollection.userInterfaceStyle;
        }
        NCLRDarkMode = style != UIUserInterfaceStyleLight;
    }
}

static void NCLRThemeLoad(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *savedMode = [defaults objectForKey:kNCLRThemeModeKey];
    if ([savedMode isKindOfClass:NSNumber.class]) {
        NSInteger mode = MAX(NCLRThemeModeSystem, MIN(NCLRThemeModeLight, savedMode.integerValue));
        NCLRThemeModeValue = (NCLRThemeMode)mode;
    } else {
        NSNumber *legacyDark = [defaults objectForKey:kNCLRThemeKey];
        NCLRThemeModeValue = [legacyDark isKindOfClass:NSNumber.class]
            ? (legacyDark.boolValue ? NCLRThemeModeDark : NCLRThemeModeLight)
            : NCLRThemeModeSystem;
    }
    NCLRThemeResolveFromTraitCollection(UITraitCollection.currentTraitCollection);
}

static void NCLRThemeSet(NCLRThemeMode mode, UITraitCollection *traitCollection) {
    NCLRThemeModeValue = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:kNCLRThemeModeKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kNCLRThemeKey];
    NCLRThemeResolveFromTraitCollection(traitCollection);
}

static UIUserInterfaceStyle NCLRThemeOverrideStyle(void) {
    if (NCLRThemeModeValue == NCLRThemeModeDark) return UIUserInterfaceStyleDark;
    if (NCLRThemeModeValue == NCLRThemeModeLight) return UIUserInterfaceStyleLight;
    return UIUserInterfaceStyleUnspecified;
}

/// The launcher palette is authored for the dark theme. Light mode inverts
/// near-neutral colours so backgrounds, cards, text and hairlines flip
/// together; saturated accents keep their hue.
static UIColor *NCLRColor(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    if (!NCLRDarkMode) {
        if (g >= 0.65 && g - r >= 0.22 && g - b >= 0.15) {
            return [UIColor colorWithRed:0.08 green:0.39 blue:0.23 alpha:a];
        }
        CGFloat hi = MAX(r, MAX(g, b));
        CGFloat lo = MIN(r, MIN(g, b));
        if (hi - lo <= 0.10 || hi <= 0.12) {
            if (hi >= 0.86) {
                CGFloat ink = 0.08 + 0.18 * (1.0 - hi);
                r = ink; g = ink; b = ink;
            } else if (hi >= 0.30) {
                CGFloat ink = 0.26 + 0.55 * (1.0 - hi);
                r = ink; g = ink; b = ink;
            } else {
                r = 1.0 - r; g = 1.0 - g; b = 1.0 - b;
            }
        }
    }
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

static UIColor *NCLRSurface(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.075 green:0.095 blue:0.115 alpha:1]
                        : [UIColor colorWithRed:1.0 green:1.0 blue:1.0 alpha:1];
}

static UIColor *NCLRCanvas(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.045 green:0.065 blue:0.085 alpha:1]
                        : [UIColor colorWithRed:0.906 green:0.910 blue:0.929 alpha:1];
}

static UIColor *NCLRSunkenSurface(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.015 green:0.035 blue:0.055 alpha:1]
                        : [UIColor colorWithRed:0.875 green:0.886 blue:0.906 alpha:1];
}

static UIColor *NCLRRaisedSurface(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.105 green:0.135 blue:0.165 alpha:1]
                        : [UIColor colorWithRed:0.933 green:0.937 blue:0.953 alpha:1];
}

static UIColor *NCLRBorder(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.075 green:0.095 blue:0.115 alpha:1]
                        : [UIColor colorWithRed:0.92 green:0.95 blue:0.95 alpha:1];
}

static UIColor *NCLRAccent(void) {
    return NCLRDarkMode ? [UIColor colorWithRed:0.30 green:0.85 blue:0.68 alpha:1]
                        : [UIColor colorWithRed:0.05 green:0.39 blue:0.31 alpha:1];
}

static UIColor *NCLRSidebarSelectionColor(void) {
    return NCLRDarkMode ? [UIColor colorWithWhite:1.0 alpha:0.10]
                        : [UIColor colorWithWhite:0.55 alpha:0.22];
}

static UIColor *NCLRSidebarSelectedForeground(void) {
    return NCLRDarkMode ? [UIColor colorWithWhite:0.94 alpha:1.0]
                        : [UIColor colorWithWhite:0.14 alpha:1.0];
}

static UIColor *NCLRSidebarUnselectedForeground(void) {
    return NCLRDarkMode ? [UIColor colorWithWhite:0.68 alpha:1.0]
                        : [UIColor colorWithWhite:0.46 alpha:1.0];
}

static BOOL NCLRTokenExpired(NSString *token) {
    if (![token isKindOfClass:NSString.class] || token.length == 0) return YES;
    NSArray<NSString *> *parts = [token componentsSeparatedByString:@"."];
    if (parts.count < 2) return YES;
    NSString *payload = parts[1];
    payload = [payload stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    payload = [payload stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (payload.length % 4 != 0) payload = [payload stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:payload options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!data) return YES;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return YES;
    id exp = json[@"exp"];
    if (![exp respondsToSelector:@selector(doubleValue)]) return YES;
    return [exp doubleValue] <= [[NSDate date] timeIntervalSince1970] + 60.0;
}

static NSString *NCLRString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSString *NCLRDocuments(void) {
    NSArray<NSString *> *paths =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return paths.firstObject ?: NSTemporaryDirectory();
}

/// A user-visible switch: dropping a file into Documents (Files app, no
/// rebuild) flips a diagnostic or compatibility behaviour on one device.
static BOOL NCLRFlagFile(NSString *name) {
    return [[NSFileManager defaultManager]
        fileExistsAtPath:[NCLRDocuments() stringByAppendingPathComponent:name]];
}
#pragma mark - Startup diagnostics

/// A plain-text breadcrumb trail in Documents (reachable through the Files app
/// because UIFileSharingEnabled is on). A device that crashes or shows a black
/// screen before a debugger can attach leaves its last stage and signal here,
/// which is what the iOS 17/18 reports need in order to be fixed by evidence.
static NSString *NCLRStartupLogPath(void) {
    return [NCLRDocuments() stringByAppendingPathComponent:@"nclr-startup.log"];
}

static void NCLRLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSString *line = [NSString stringWithFormat:@"%.3f %@\n",
                      NSDate.date.timeIntervalSince1970, message];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = NCLRStartupLogPath();
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [data writeToFile:path atomically:YES];
        return;
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) return;
    @try {
        [handle seekToEndOfFile];
        [handle writeData:data];
    } @catch (__unused NSException *exception) {
    } @finally {
        [handle closeFile];
    }
}

/// The game and whatever the system already plays — Apple Music, a
/// picture-in-picture video — share one output. A plain playback session
/// interrupts them as soon as the engine starts, and a picture-in-picture
/// player pauses with the interruption, so the session is activated mixable.
/// `NCLRGameAudioActive` lets interruption recovery re-arm that session only
/// while the game runs instead of waking a silent session up in the launcher.
static BOOL NCLRGameAudioActive = NO;

static BOOL NCLRConfigureAudioSessionForMixing(void) {
    AVAudioSession *audio = AVAudioSession.sharedInstance;
    NSError *error = nil;
    if (![audio setCategory:AVAudioSessionCategoryPlayback
                withOptions:AVAudioSessionCategoryOptionMixWithOthers
                      error:&error]) {
        NCLRLog(@"audio: mixable playback refused: %@", error.localizedDescription);
        error = nil;
        [audio setCategory:AVAudioSessionCategoryPlayback error:&error];
        if (error) NCLRLog(@"audio: playback refused: %@", error.localizedDescription);
    }
    [audio setMode:AVAudioSessionModeDefault error:NULL];
    error = nil;
    if (![audio setActive:YES error:&error]) {
        NCLRLog(@"audio: activation refused: %@", error.localizedDescription);
        return NO;
    }
    return YES;
}

/// After a call, keyboard dictation or a route change iOS deactivates the session and stops
/// the Core Audio unit; cpal does not always report that as an error, so the engine keeps a
/// silent stream that looks healthy. Reactivating the session is not enough: the output has
/// to be opened again, which the shell asks of the engine (`horizon_ios_audio_output_changed`).
/// One request per event: several notifications can arrive for one dictation, and reopening
/// the stream each time would crackle. The engine repeats a failed open on its own.
static CFTimeInterval NCLRLastAudioRecovery = 0.0;
static NSInteger NCLRAudioRetryPending = 0;

static void NCLRRecoverGameAudio(NSString *why) {
    if (!NCLRGameAudioActive) return;
    if (NCLRAudioRetryPending > 0) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - NCLRLastAudioRecovery < 0.25) return;
    NCLRLastAudioRecovery = now;
    if (!NCLRConfigureAudioSessionForMixing()) {
        // A call can still hold the session: one delayed retry, then the engine's own
        // two-second retry covers the rest.
        NCLRAudioRetryPending = 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NCLRAudioRetryPending = 0;
            if (!NCLRGameAudioActive) return;
            NCLRConfigureAudioSessionForMixing();
            horizon_ios_audio_output_changed();
        });
        return;
    }
    horizon_ios_audio_output_changed();
    NCLRLog(@"audio: recovered after %@", why);
}

static char NCLRCrashLogPath[PATH_MAX];

/// Async-signal-safe enough for a last word: the path was copied at install
/// time, and only open/write/backtrace are used before re-raising.
static void NCLRWriteCrashAndReraise(int signalNumber) {
    int descriptor = open(NCLRCrashLogPath, O_WRONLY | O_APPEND | O_CREAT, 0644);
    if (descriptor >= 0) {
        char header[128];
        int length = snprintf(header, sizeof(header), "\nFATAL signal %d\n", signalNumber);
        if (length > 0) {
            ssize_t ignored = write(descriptor, header, (size_t)length);
            (void)ignored;
        }
        void *frames[64];
        int count = backtrace(frames, 64);
        backtrace_symbols_fd(frames, count, descriptor);
        close(descriptor);
    }
    signal(signalNumber, SIG_DFL);
    raise(signalNumber);
}

static void NCLRUncaughtException(NSException *exception) {
    NCLRLog(@"uncaught %@: %@\n%@", exception.name, exception.reason,
            [exception.callStackSymbols componentsJoinedByString:@"\n"]);
}

static void NCLRInstallCrashHandlers(void) {
    NSString *path = NCLRStartupLogPath();
    strlcpy(NCLRCrashLogPath, path.fileSystemRepresentation, sizeof(NCLRCrashLogPath));
    NSSetUncaughtExceptionHandler(&NCLRUncaughtException);
    const int signals[] = {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE};
    for (size_t index = 0; index < sizeof(signals) / sizeof(signals[0]); index++) {
        signal(signals[index], NCLRWriteCrashAndReraise);
    }
}

/// Whether this display really shows extended range. The engine asks Metal for an
/// HDR10 (PQ) swapchain, and some iPads answer yes even when the panel cannot show
/// it: the picture then comes out black while the music keeps playing. Gate HDR on
/// the screen's potential EDR headroom instead; an SDR screen gets SDR output.
static BOOL NCLRDisplayOffersHDR(void) {
    if (@available(iOS 16.0, *)) {
        return UIScreen.mainScreen.potentialEDRHeadroom > 1.01;
    }
    return NO;
}

static NSString *NCLRWasmRefusalText(void) {
    NSString *path = [NCLRDocuments() stringByAppendingPathComponent:@"nclr-wasm-refusals.txt"];
    NSString *text = [NSString stringWithContentsOfFile:path
                                              encoding:NSUTF8StringEncoding
                                                 error:nil];
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void NCLRCreateDirectory(NSString *path) {
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

static NSString *NCLRReadAccountSecret(NSString *account) {
    NSDictionary *query = @{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : kNCLRService,
        (__bridge id)kSecAttrAccount : account,
        (__bridge id)kSecReturnData : @YES,
        (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess ||
        result == NULL) {
        return nil;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static BOOL NCLRWriteAccountSecret(NSString *account, NSString *value) {
    NSDictionary *query = @{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : kNCLRService,
        (__bridge id)kSecAttrAccount : account,
    };
    if (value.length == 0) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        return status == errSecSuccess || status == errSecItemNotFound;
    }
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *update = @{(__bridge id)kSecValueData : data};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)update);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [query mutableCopy];
        add[(__bridge id)kSecValueData] = data;
        add[(__bridge id)kSecAttrAccessible] =
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    return status == errSecSuccess;
}

static NSString *NCLRAuthRefreshKey(NSString *accountKey) {
    return [accountKey stringByAppendingString:@":microsoft-refresh"];
}

static NSString *NCLRAuthRefreshToken(NSString *accountKey) {
    return NCLRReadAccountSecret(NCLRAuthRefreshKey(accountKey));
}

static NSString *NCLRAuthCachedMicrosoftKey(NSString *accountKey) {
    return [accountKey stringByAppendingString:@":microsoft-access"];
}

static NSString *NCLRAuthCachedMicrosoftToken(NSString *accountKey) {
    return NCLRReadAccountSecret(NCLRAuthCachedMicrosoftKey(accountKey));
}

static BOOL NCLRAuthCanRenewAccount(NSString *accountKey) {
    if (NCLRAuthRefreshToken(accountKey).length) return YES;
    NSString *microsoftToken = NCLRAuthCachedMicrosoftToken(accountKey);
    return microsoftToken.length && !NCLRTokenExpired(microsoftToken);
}

@interface NCLRDisplayCadence : NSObject
- (void)displayTick:(CADisplayLink *)link;
@end

@implementation NCLRDisplayCadence
- (void)displayTick:(CADisplayLink *)link {
    // Keep the iOS display cadence request active. Metal presents via VSync.
    (void)link;
}
@end

// Runs on a dedicated queue so the 120 FPS render loop cannot starve the
// samples. Device motion is fused and low-pass filtered, then integrated with
// hardware timestamps so frame drops do not change the turn. The manager can
// report unavailable for a moment right after launch, and iOS stops updates
// in the background, so this controller keeps retrying while a game is
// running instead of giving up for the whole session.
@interface NCLRGyro : NSObject
@property (nonatomic, strong) CMMotionManager *motion;
@property (nonatomic, strong) NSOperationQueue *queue;
@property (nonatomic, strong) NSTimer *retry;
@property (nonatomic, weak) UIWindowScene *scene;
@property (nonatomic, assign) CGFloat sensitivity;
@property (nonatomic, assign) BOOL invertX;
@property (nonatomic, assign) BOOL invertY;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) double direction;
+ (instancetype)shared;
- (void)startWithScene:(UIWindowScene *)scene
           sensitivity:(CGFloat)sensitivity
               invertX:(BOOL)invertX
               invertY:(BOOL)invertY;
- (void)stop;
@end

@implementation NCLRGyro
+ (instancetype)shared {
    static NCLRGyro *gyro;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gyro = [[NCLRGyro alloc] init]; });
    return gyro;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        self.queue = [NSOperationQueue new];
        self.queue.maxConcurrentOperationCount = 1;
        self.queue.qualityOfService = NSQualityOfServiceUserInteractive;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(appBecameActive)
                       name:UIApplicationDidBecomeActiveNotification object:nil];
        [center addObserver:self selector:@selector(appResignedActive)
                       name:UIApplicationWillResignActiveNotification object:nil];
        [center addObserver:self selector:@selector(orientationChanged)
                       name:UIDeviceOrientationDidChangeNotification object:nil];
    }
    return self;
}

- (void)startWithScene:(UIWindowScene *)scene
           sensitivity:(CGFloat)sensitivity
               invertX:(BOOL)invertX
               invertY:(BOOL)invertY {
    self.scene = scene;
    self.sensitivity = sensitivity;
    self.invertX = invertX;
    self.invertY = invertY;
    self.enabled = YES;
    [self readDirection];
    [self attach];
}

- (void)stop {
    self.enabled = NO;
    [self stopUpdates];
}

- (void)appBecameActive {
    if (self.enabled) {
        [self readDirection];
        [self attach];
    }
}

- (void)appResignedActive {
    [self stopUpdates];
}

- (void)orientationChanged {
    if (self.enabled) [self readDirection];
}

// Interface orientation must be read on the main queue. The app is locked to
// landscape, so this sign only flips when the device is rotated 180 degrees.
- (void)readDirection {
    UIInterfaceOrientation orientation = self.scene.interfaceOrientation;
    self.direction = orientation == UIInterfaceOrientationLandscapeLeft ? 1.0 : -1.0;
}

- (void)stopUpdates {
    [self.motion stopDeviceMotionUpdates];
    [self.retry invalidate];
    self.retry = nil;
}

- (void)scheduleRetry {
    if (self.retry || !self.enabled) return;
    __weak typeof(self) weakSelf = self;
    self.retry = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        NCLRGyro *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.retry = nil;
        [strongSelf attach];
    }];
}

- (void)attach {
    if (!self.enabled) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (!self.motion) {
        self.motion = [CMMotionManager new];
    }
    if (self.motion.deviceMotionActive) return;
    if (!self.motion.deviceMotionAvailable) {
        [self scheduleRetry];
        return;
    }
    self.motion.deviceMotionUpdateInterval = 1.0 / 120.0;
    __block NSTimeInterval previous = 0;
    __block double smoothYaw = 0.0;
    __block double smoothPitch = 0.0;
    __weak typeof(self) weakSelf = self;
    [self.motion startDeviceMotionUpdatesToQueue:self.queue
                                     withHandler:^(CMDeviceMotion *sample, NSError *error) {
        NCLRGyro *strongSelf = weakSelf;
        if (error || !sample || !strongSelf || !strongSelf.enabled) {
            previous = 0;
            smoothYaw = smoothPitch = 0.0;
            if (error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [NCLRGyro.shared stopUpdates];
                    [NCLRGyro.shared scheduleRetry];
                });
            }
            return;
        }
        NSTimeInterval elapsed = previous > 0 ? sample.timestamp - previous : 0;
        if (elapsed <= 0 || elapsed > 0.1) {
            // The first sample only seeds the clock; a long gap resets the
            // filter. Keeping the timestamp here is what lets the next sample
            // produce motion: writing 0 back would make every frame look like
            // a first frame and discard the gyro forever.
            previous = sample.timestamp;
            smoothYaw = smoothPitch = 0.0;
            return;
        }
        previous = sample.timestamp;
        double direction = strongSelf.direction;
        double yawRate = sample.rotationRate.x;
        double pitchRate = sample.rotationRate.y;
        // Follow quick turns closely, while settling sensor noise when still.
        double speed = hypot(yawRate, pitchRate);
        double alpha = fmin(0.82, 0.18 + speed * 0.22);
        smoothYaw += alpha * (yawRate - smoothYaw);
        smoothPitch += alpha * (pitchRate - smoothPitch);
        const double deadzone = 0.006;
        double yaw = fabs(smoothYaw) < deadzone ? 0.0 : smoothYaw;
        double pitch = fabs(smoothPitch) < deadzone ? 0.0 : smoothPitch;
        const double radiansToMouseUnits = 180.0 / (M_PI * 0.15);
        if (yaw || pitch) {
            CGFloat sensitivity = strongSelf.sensitivity;
            double scale = direction * elapsed * sensitivity * radiansToMouseUnits;
            double dx = (strongSelf.invertX ? -yaw : yaw) * scale;
            double dy = (strongSelf.invertY ? -pitch : pitch) * scale;
            const double maxStep = 24.0;
            dx = fmax(-maxStep, fmin(maxStep, dx));
            dy = fmax(-maxStep, fmin(maxStep, dy));
            horizon_ios_add_motion(dx, dy);
        }
    }];
}
@end

static void NCLRRunOnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

// Raw reports can arrive at the mouse's polling rate (up to 1 kHz). They are
// merged here and sent to the engine once per displayed frame, so the main
// queue is not flooded and the view turns evenly.
// The motion path reads these mirrors of the launcher input preferences.
static BOOL NCLRMouseInvertX = NO;
static BOOL NCLRMouseInvertY = NO;
static BOOL NCLRMouseSwapAxes = NO;
static CGFloat NCLRMouseSensitivity = 1.5;
typedef NS_ENUM(NSInteger, NCLRMouseCursorStyle) {
    NCLRMouseCursorDot,
    NCLRMouseCursorSystem,
    NCLRMouseCursorCustom,
};
static NCLRMouseCursorStyle NCLRMouseCursorStyleValue = NCLRMouseCursorDot;

static NSArray<NSNumber *> *NCLRMouseCursorStyleOrder(void) {
    return @[@(NCLRMouseCursorSystem), @(NCLRMouseCursorDot), @(NCLRMouseCursorCustom)];
}
/// L54's virtual-mouse drag mode: a one-finger drag outside the touch
/// controls turns the view through the mouse path while the on-screen
/// controls stay alive. Enabled from the saved preference or the
/// `virtual-mouse.txt` flag in Documents.
static BOOL NCLRVirtualMouseMode = NO;

/// Whether the touch controls tick the phone's haptics: on unless the keymap
/// says `touchHaptics: false`. Read once per game start, like the touch layout.
static BOOL NCLRTouchHapticsPreference(void) {
    NSData *data = [NSData dataWithContentsOfFile:
        [NCLRDocuments() stringByAppendingPathComponent:@"keymap.json"]];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![json isKindOfClass:NSDictionary.class]) return YES;
    NSNumber *enabled = json[@"touchHaptics"];
    return [enabled isKindOfClass:NSNumber.class] ? enabled.boolValue : YES;
}

/// A window that resigned key stops the engine's mouse-look events until it
/// becomes key again. iOS can leave the game window resigned with nothing
/// taking its place after system UI or returning from the background, so a
/// visible window is made key when no window holds the key.
static void NCLRRestoreVisibleKeyWindow(void) {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    UIWindow *candidate = nil;
    BOOL anyKey = NO;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01 || !window.userInteractionEnabled) continue;
            if (window.isKeyWindow) anyKey = YES;
            if (!candidate && window.canBecomeKeyWindow) candidate = window;
        }
    }
    if (!anyKey && candidate) {
        [candidate makeKeyWindow];
    }
}

typedef NS_ENUM(NSInteger, NCLRInputRoute) {
    NCLRInputRouteLegacyPhone,
    NCLRInputRouteModernPhone,
    NCLRInputRoutePad,
    NCLRInputRouteDefault,
};

static NCLRInputRoute NCLRInputRouteForDevice(UIUserInterfaceIdiom idiom, NSOperatingSystemVersion version) {
    if (idiom == UIUserInterfaceIdiomPad) return NCLRInputRoutePad;
    if (idiom != UIUserInterfaceIdiomPhone) return NCLRInputRouteDefault;
    if (version.majorVersion <= 18) return NCLRInputRouteLegacyPhone;
    if (version.majorVersion >= 26) return NCLRInputRouteModernPhone;
    return NCLRInputRouteDefault;
}

static NCLRInputRoute NCLRCurrentInputRoute(void) {
    static NCLRInputRoute route;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
        route = NCLRInputRouteForDevice(UIDevice.currentDevice.userInterfaceIdiom, version);
        NCLRLog(@"input: keyboard/mouse route=%ld iOS=%ld.%ld.%ld", (long)route,
                (long)version.majorVersion, (long)version.minorVersion, (long)version.patchVersion);
    });
    return route;
}

static BOOL NCLRUsesPhoneMouseCapture(void) {
    return NCLRCurrentInputRoute() == NCLRInputRouteLegacyPhone;
}

/// iPadOS 18 and older use the same window-level touch dispatch as an iPhone
/// of that generation. winit's run loop cannot be entered from inside UIKit's
/// own touch dispatch, and the transparent overlay must forward a finger
/// before UIKit delivers it. Pointer lock, hover and the Escape responder
/// stay on the iPad route.
static BOOL NCLRLegacyTouchDispatch(void) {
    NCLRInputRoute route = NCLRCurrentInputRoute();
    if (route == NCLRInputRouteLegacyPhone) return YES;
    if (route != NCLRInputRoutePad) return NO;
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion <= 18;
}

// Modern iPhone input shares the UIKit/GCMouse transport with iPad, while
// pointer visibility and lock policy are owned by this iPhone-only adapter.
@interface NCLRModernPhoneInputPolicy : NSObject <UIPointerInteractionDelegate>
@property (nonatomic, strong) UIPointerInteraction *gamePointer;
@property (nonatomic, strong) UIPointerInteraction *overlayPointer;
@property (nonatomic) BOOL pointerHidden;
- (BOOL)wantsPointerLockForMouseLook:(BOOL)mouseLook;
- (void)updateGameView:(UIView *)gameView overlayView:(UIView *)overlayView hidden:(BOOL)hidden;
@end

@implementation NCLRModernPhoneInputPolicy
- (BOOL)wantsPointerLockForMouseLook:(BOOL)mouseLook {
    return mouseLook || NCLRMouseCursorStyleValue != NCLRMouseCursorSystem;
}

- (void)updateGameView:(UIView *)gameView overlayView:(UIView *)overlayView hidden:(BOOL)hidden {
    BOOL changed = self.pointerHidden != hidden;
    self.pointerHidden = hidden;
    if (self.gamePointer.view != gameView) {
        [self.gamePointer.view removeInteraction:self.gamePointer];
        self.gamePointer = nil;
        if (gameView) {
            self.gamePointer = [[UIPointerInteraction alloc] initWithDelegate:self];
            [gameView addInteraction:self.gamePointer];
        }
        changed = YES;
    }
    if (self.overlayPointer.view != overlayView) {
        [self.overlayPointer.view removeInteraction:self.overlayPointer];
        self.overlayPointer = nil;
        if (overlayView) {
            self.overlayPointer = [[UIPointerInteraction alloc] initWithDelegate:self];
            [overlayView addInteraction:self.overlayPointer];
        }
        changed = YES;
    }
    if (changed) {
        [self.gamePointer invalidate];
        [self.overlayPointer invalidate];
        NCLRLog(@"input: modern iPhone system pointer hidden=%d", hidden);
    }
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                      regionForRequest:(UIPointerRegionRequest *)request
                         defaultRegion:(UIPointerRegion *)defaultRegion {
    (void)request;
    (void)defaultRegion;
    if (!self.pointerHidden || !interaction.view) return nil;
    return [UIPointerRegion regionWithRect:interaction.view.bounds identifier:nil];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    (void)interaction;
    (void)region;
    return self.pointerHidden ? [UIPointerStyle hiddenPointerStyle] : nil;
}
@end

/// Horizon PE's model first: winit's own view receives the fingers, as it does
/// on every other platform. The transparent overlay is the fallback for a
/// device whose game view truly gets none, and only `force-touch-bridge.txt`
/// installs it. `disable-touch-bridge.txt` still wins for a clean comparison.
static BOOL NCLRNeedsTouchBridge(void) {
    static BOOL enabled;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        enabled = NO;
        if (NCLRFlagFile(@"force-touch-bridge.txt")) {
            enabled = YES;
        }
        if (NCLRFlagFile(@"disable-touch-bridge.txt")) {
            enabled = NO;
        }
        NCLRLog(@"touch bridge: %s (iOS %ld legacy=%d)", enabled ? "overlay" : "winit view",
                (long)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                NCLRLegacyTouchDispatch());
    });
    return enabled;
}

@interface NCLRTouchOverlayWindow : UIWindow
@end

@implementation NCLRTouchOverlayWindow
- (BOOL)canBecomeKeyWindow {
    return NO;
}
@end

static void NCLRLogLegacyTouchEvent(UIEvent *event, UIWindow *overlay, UIWindow *gameWindow, NSString *stage) {
    NSUInteger overlayTouches = overlay ? [event touchesForWindow:overlay].count : 0;
    for (UITouch *touch in event.allTouches) {
        if (touch.phase != UITouchPhaseBegan) continue;
        UIWindow *window = touch.window;
        CGPoint point = overlay ? [touch locationInView:overlay] : CGPointZero;
        NCLRLog(@"touch diag: %@ t=%.6f type=%ld window=%@ overlayMatch=%d gameMatch=%d view=%@ overlayPresent=%d overlayHidden=%d overlayHitBounds=%d overlayTouches=%lu",
                stage, touch.timestamp, (long)touch.type, NSStringFromClass(window.class) ?: @"none",
                overlay && window == overlay, gameWindow && window == gameWindow,
                NSStringFromClass(touch.view.class) ?: @"none", overlay != nil, overlay.hidden,
                overlay && CGRectContainsPoint(overlay.bounds, point), (unsigned long)overlayTouches);
    }
}

/// The overlay is the touch target. Its view receives each finger directly
/// and forwards it to the game without waiting for a gesture recognizer.
@interface NCLRTouchForwarder : UIView
@property (nonatomic, weak) UIView *gameView;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *activeTouches;
@property (nonatomic, copy) NSSet<UITouch *> *preDispatchedTouches;
@property (nonatomic, strong) UITouch *mouseContact;
@property (nonatomic, strong) NSHashTable<UITouch *> *mouseContacts;
/// The shared mouse-contact table, read here for the iPad route that shares
/// the window-level dispatch without the legacy phone's event filter.
@property (nonatomic, strong) NSHashTable<UITouch *> *sharedMouseContacts;
@property (nonatomic, assign) BOOL loggedLegacyTouch;
- (void)logLegacyTouchResult:(NSString *)result touch:(UITouch *)touch phase:(NSInteger)phase;
- (void)dispatchLegacyTouchEvent:(UIEvent *)event;
- (void)cancelActiveTouches;
@end

@implementation NCLRTouchForwarder
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.multipleTouchEnabled = YES;
        _activeTouches = [NSMutableSet set];
    }
    return self;
}

- (void)logLegacyTouchResult:(NSString *)result touch:(UITouch *)touch phase:(NSInteger)phase {
    if (phase != 0 || !NCLRLegacyTouchDispatch() || !NCLRHardwareGameActive) return;
    static NSUInteger directLogs, otherLogs;
    NSUInteger *count = touch.type == UITouchTypeDirect ? &directLogs : &otherLogs;
    if (*count >= 24) return;
    *count += 1;
    NCLRLog(@"touch diag: bridge %@ t=%.6f type=%ld", result, touch.timestamp, (long)touch.type);
}

- (void)forwardTouches:(NSSet<UITouch *> *)touches phase:(NSInteger)phase {
    UIView *view = self.gameView;
    if (!view) {
        for (UITouch *touch in touches) [self logLegacyTouchResult:@"no game view" touch:touch phase:phase];
        return;
    }
    UIScreen *screen = view.window.screen ?: UIScreen.mainScreen;
    CGFloat scale = screen.scale > 0.0 ? screen.scale : 1.0;
    for (UITouch *touch in touches) {
        // Indirect pointer clicks are handled by the hardware mouse path. iPadOS
        // 18 and older on the Pad route share this dispatch without the legacy
        // phone's `consumePhoneMouseTouchEvent` filter, so a trackpad or mouse
        // click must not reach the touch layer here.
        if (touch.type != UITouchTypeDirect && touch.type != UITouchTypePencil) {
            [self logLegacyTouchResult:@"indirect contact" touch:touch phase:phase];
            continue;
        }
        if (touch == self.mouseContact || [self.mouseContacts containsObject:touch] ||
            [self.sharedMouseContacts containsObject:touch]) {
            [self logLegacyTouchResult:@"mouse contact" touch:touch phase:phase];
            continue;
        }
        if ([self.preDispatchedTouches containsObject:touch]) {
            [self logLegacyTouchResult:@"already dispatched" touch:touch phase:phase];
            continue;
        }
        NSNumber *key = @(0x8000000000000000ULL | (uint64_t)(uintptr_t)touch);
        BOOL active = [self.activeTouches containsObject:key];
        if (phase == 0) {
            if (active) {
                [self logLegacyTouchResult:@"already active" touch:touch phase:phase];
                continue;
            }
            [self.activeTouches addObject:key];
        } else {
            if (!active) continue;
            if (phase == 2 || phase == 3) [self.activeTouches removeObject:key];
        }
        CGPoint point = [touch locationInView:view];
        horizon_ios_touch(key.unsignedLongLongValue, phase, point.x * scale, point.y * scale);
        [self logLegacyTouchResult:@"sent to Rust" touch:touch phase:phase];
    }
}

- (void)dispatchLegacyTouchEvent:(UIEvent *)event {
    UIWindow *overlay = self.window;
    if (!overlay || overlay.hidden || event.type != UIEventTypeTouches) return;
    NSSet<UITouch *> *touches = [event touchesForWindow:overlay];
    if (touches.count == 0) return;
    UIWindow *gameWindow = self.gameView.window;
    if (gameWindow && !gameWindow.isKeyWindow) [gameWindow makeKeyWindow];
    for (UITouch *touch in touches) {
        switch (touch.phase) {
            case UITouchPhaseBegan:
                [self forwardTouches:[NSSet setWithObject:touch] phase:0];
                if (!self.loggedLegacyTouch && touch.type == UITouchTypeDirect) {
                    self.loggedLegacyTouch = YES;
                    NCLRLog(@"input: forwarded legacy overlay touch (key=%d)", gameWindow.isKeyWindow);
                }
                break;
            case UITouchPhaseMoved: [self forwardTouches:[NSSet setWithObject:touch] phase:1]; break;
            case UITouchPhaseEnded: [self forwardTouches:[NSSet setWithObject:touch] phase:2]; break;
            case UITouchPhaseCancelled: [self forwardTouches:[NSSet setWithObject:touch] phase:3]; break;
            default: break;
        }
    }
    // UIKit still dispatches the event. The overlay responders skip only the
    // contacts already forwarded for this dispatch.
    self.preDispatchedTouches = touches;
}

- (void)cancelActiveTouches {
    NSSet<NSNumber *> *active = [self.activeTouches copy];
    [self.activeTouches removeAllObjects];
    for (NSNumber *key in active) {
        horizon_ios_touch(key.unsignedLongLongValue, 3, 0.0, 0.0);
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    UIWindow *window = self.gameView.window;
    if (window && !window.isKeyWindow) [window makeKeyWindow];
    [self forwardTouches:touches phase:0];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self forwardTouches:touches phase:1];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self forwardTouches:touches phase:2];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self forwardTouches:touches phase:3];
}
@end

/// The shell publishes the saved mode. Horizon owns virtual pointer contacts,
/// menu buttons and scrolling through the same raw-touch route as its controls.
@interface NCLRVirtualMouse : NSObject
+ (instancetype)shared;
- (void)start;
- (void)stop;
- (void)attach;
- (void)refresh;
@end

/// Horizon PE's two-finger scroll, for the screens that take touches. A
/// menu's wheel could otherwise only come from a real wheel, so a finger
/// could not list past the first screenful (the merchant's later offers,
/// the world list, the recipe book). Two fingers scroll; one finger is
/// still the menu cursor.
@interface NCLRMenuWheel : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIPanGestureRecognizer *pan;
@property (nonatomic, weak) UIWindow *host;
@property (nonatomic, assign) CGFloat x;
@property (nonatomic, assign) CGFloat y;
+ (instancetype)shared;
- (void)refresh;
@end

// Stable bridge flags. Rust translates these to Horizon's positional buttons.
typedef NS_OPTIONS(uint32_t, NCLRGamepadButtons) {
    NCLRGamepadSouth = 1u << 0,
    NCLRGamepadEast = 1u << 1,
    NCLRGamepadWest = 1u << 2,
    NCLRGamepadNorth = 1u << 3,
    NCLRGamepadLeftBumper = 1u << 4,
    NCLRGamepadRightBumper = 1u << 5,
    NCLRGamepadSelect = 1u << 8,
    NCLRGamepadStart = 1u << 9,
    NCLRGamepadLeftStick = 1u << 10,
    NCLRGamepadRightStick = 1u << 11,
    NCLRGamepadUp = 1u << 12,
    NCLRGamepadDown = 1u << 13,
    NCLRGamepadLeft = 1u << 14,
    NCLRGamepadRight = 1u << 15,
};

typedef NS_ENUM(int, NCLRGamepadFamily) {
    NCLRGamepadNone,
    NCLRGamepadXbox,
    NCLRGamepadPlayStation,
    NCLRGamepadNintendo,
    NCLRGamepadDualShock4,
    NCLRGamepadDualShock3,
    NCLRGamepadSteam,
    NCLRGamepadGeneric,
};

static GCExtendedGamepad *NCLRGamepadProfile;
static BOOL NCLRGamepadSuspended;
/// Bumped whenever the pad the game reads changes, or the pad goes away. A
/// Core Haptics engine belongs to one controller, so an engine from an older
/// generation is thrown away rather than played on a pad nobody holds.
static uint64_t NCLRGamepadGeneration;
/// Refreshes in a row with no controller. A Bluetooth pad can drop out of
/// GameController for a moment while it rekeys; keeping the last pad for a few
/// ticks is better than flapping the touch controls and the pad UI for it.
static NSInteger NCLRGamepadMissTicks;

/// iOS gives a game pad no motor call: a DualSense/DualShock plays haptics
/// through Core Haptics, one engine per controller. The engine queues a pulse
/// (intensity, milliseconds) and this plays it.
@interface NCLRPadHaptics : NSObject
@property (nonatomic, strong) CHHapticEngine *engine;
@property (nonatomic, weak) GCController *controller;
/// The pad selection this engine was built for.
@property (nonatomic, assign) uint64_t generation;
+ (void)playPendingPulseForPad:(GCExtendedGamepad *)pad generation:(uint64_t)generation;
+ (void)stop;
@end

@implementation NCLRPadHaptics

+ (instancetype)shared {
    static NCLRPadHaptics *haptics;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ haptics = [[NCLRPadHaptics alloc] init]; });
    return haptics;
}

/// Throw the engine away without starting anything. The next pulse builds one
/// for the pad it is played on, which is what keeps a controller that went
/// away, or a media server that restarted, from leaving a dead engine behind.
- (void)discardEngine {
    self.engine.stoppedHandler = nil;
    self.engine.resetHandler = nil;
    [self.engine stopWithCompletionHandler:nil];
    self.engine = nil;
    self.controller = nil;
    self.generation = 0;
}

/// Core Haptics reports a stopped or reset engine on its own queue. Only mark
/// the engine unusable here; recovery happens on the next pulse, on the main
/// thread, for whichever pad is current then.
- (void)installHandlers {
    __weak NCLRPadHaptics *weakSelf = self;
    __weak CHHapticEngine *weakEngine = self.engine;
    dispatch_block_t discardStoppedEngine = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            NCLRPadHaptics *haptics = weakSelf;
            CHHapticEngine *engine = weakEngine;
            if (engine && haptics.engine == engine) [haptics discardEngine];
        });
    };
    self.engine.stoppedHandler = ^(CHHapticEngineStoppedReason reason) {
        (void)reason;
        discardStoppedEngine();
    };
    self.engine.resetHandler = discardStoppedEngine;
}

+ (void)playPendingPulseForPad:(GCExtendedGamepad *)pad generation:(uint64_t)generation {
    uint64_t pulse = horizon_ios_take_rumble();
    if (pulse == 0) return;
    NCLRPadHaptics *haptics = [self shared];
    GCController *controller = pad.controller;
    // A pad without haptics takes the pulse and nothing else: no engine is
    // built (or kept) for it.
    if (!controller || !controller.haptics) {
        [haptics discardEngine];
        return;
    }
    if (haptics.engine && (haptics.controller != controller || haptics.generation != generation)) {
        [haptics discardEngine];
    }
    NSError *error = nil;
    if (!haptics.engine) {
        CHHapticEngine *engine = [controller.haptics createEngineWithLocality:GCHapticsLocalityDefault];
        if (!engine) return;
        haptics.engine = engine;
        haptics.controller = controller;
        haptics.generation = generation;
        [haptics installHandlers];
        if (![engine startAndReturnError:&error]) {
            NCLRLog(@"gamepad: haptics refused to start: %@", error.localizedDescription);
            [haptics discardEngine];
            return;
        }
    }
    float intensity = (float)(pulse & 0xFFFFu) / 65535.0f;
    UInt32 millis = (UInt32)((pulse >> 16) & 0xFFFFu);
    if (millis == 0) millis = 100;
    CHHapticEventParameter *strength =
        [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity
                                                      value:intensity];
    CHHapticEventParameter *sharpness =
        [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness
                                                      value:0.4f];
    CHHapticEvent *event =
        [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                                     parameters:@[strength, sharpness]
                                   relativeTime:0
                                       duration:(NSTimeInterval)millis / 1000.0];
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:@[event]
                                                           parameters:@[]
                                                                error:&error];
    if (!pattern) return;
    id<CHHapticPatternPlayer> player = [haptics.engine createPlayerWithPattern:pattern error:&error];
    // An engine that stopped between the check above and here refuses the
    // player; drop it so the next pulse starts a fresh one.
    if (!player) {
        [haptics discardEngine];
        return;
    }
    if (![player startAtTime:0 error:&error]) {
        NCLRLog(@"gamepad: haptics refused the pulse: %@", error.localizedDescription);
        [haptics discardEngine];
    }
}

+ (void)stop {
    [[self shared] discardEngine];
}
@end

static NCLRGamepadFamily NCLRGamepadFamilyForProfile(GCExtendedGamepad *profile) {
    NSString *category = profile.controller.productCategory;
    NSString *name = profile.controller.vendorName;
    if ([category isEqualToString:GCProductCategoryDualSense] ||
        [name localizedCaseInsensitiveContainsString:@"DualSense"]) {
        return NCLRGamepadPlayStation;
    }
    if ([category isEqualToString:GCProductCategoryDualShock4] ||
        [name localizedCaseInsensitiveContainsString:@"DualShock 4"]) {
        return NCLRGamepadDualShock4;
    }
    if ([name localizedCaseInsensitiveContainsString:@"DualShock 3"] ||
        [name localizedCaseInsensitiveContainsString:@"PLAYSTATION(R)3"]) {
        return NCLRGamepadDualShock3;
    }
    if ([name localizedCaseInsensitiveContainsString:@"Steam"]) return NCLRGamepadSteam;
    // Apple names the controls by position. The original symbol exposes the
    // Nintendo labels without depending on a localized controller name.
    if ([profile.buttonB.unmappedSfSymbolsName hasPrefix:@"a.circle"] ||
        [category localizedCaseInsensitiveContainsString:@"Nintendo"] ||
        [category localizedCaseInsensitiveContainsString:@"Switch"] ||
        [category localizedCaseInsensitiveContainsString:@"Joy-Con"]) {
        return NCLRGamepadNintendo;
    }
    if ([category isEqualToString:GCProductCategoryXboxOne] ||
        [name localizedCaseInsensitiveContainsString:@"Xbox"] ||
        [profile.buttonA.unmappedSfSymbolsName hasPrefix:@"a.circle"]) {
        return NCLRGamepadXbox;
    }
    return NCLRGamepadGeneric;
}

static uint32_t NCLRGamepadButtonMask(GCExtendedGamepad *pad) {
    uint32_t buttons = 0;
    if (pad.buttonA.isPressed) buttons |= NCLRGamepadSouth;
    if (pad.buttonB.isPressed) buttons |= NCLRGamepadEast;
    if (pad.buttonX.isPressed) buttons |= NCLRGamepadWest;
    if (pad.buttonY.isPressed) buttons |= NCLRGamepadNorth;
    if (pad.leftShoulder.isPressed) buttons |= NCLRGamepadLeftBumper;
    if (pad.rightShoulder.isPressed) buttons |= NCLRGamepadRightBumper;
    if (pad.buttonOptions.isPressed) buttons |= NCLRGamepadSelect;
    if (pad.buttonMenu.isPressed) buttons |= NCLRGamepadStart;
    if (pad.leftThumbstickButton.isPressed) buttons |= NCLRGamepadLeftStick;
    if (pad.rightThumbstickButton.isPressed) buttons |= NCLRGamepadRightStick;
    if (pad.dpad.up.isPressed) buttons |= NCLRGamepadUp;
    if (pad.dpad.down.isPressed) buttons |= NCLRGamepadDown;
    if (pad.dpad.left.isPressed) buttons |= NCLRGamepadLeft;
    if (pad.dpad.right.isPressed) buttons |= NCLRGamepadRight;
    return buttons;
}

static void NCLRSampleGamepad(GCExtendedGamepad *pad) {
    if (!pad || pad != NCLRGamepadProfile || NCLRGamepadSuspended) return;
    horizon_ios_gamepad_state(NCLRGamepadButtonMask(pad),
        pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value,
        pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value,
        pad.leftTrigger.value, pad.rightTrigger.value);
}

/// Drop the pad: forget its profile, tell the engine there is none and take
/// away any pulse nobody can play. A pulse queued before a background pause or
/// an unplug must not come out of whichever pad shows up next.
static void NCLRDetachGamepad(void) {
    (void)horizon_ios_take_rumble();
    NCLRGamepadGeneration += 1;
    NCLRGamepadProfile.valueChangedHandler = nil;
    NCLRGamepadProfile = nil;
    NCLRGamepadMissTicks = 0;
    horizon_ios_gamepad_device(NCLRGamepadNone);
    [NCLRPadHaptics stop];
}

static void NCLRStopGamepad(void) {
    NCLRGamepadSuspended = YES;
    NCLRDetachGamepad();
}

/// The pad the game should read now, or nil. Horizon PE reads the controller
/// the player is actually using (`GCController.current`), not the first one
/// that ever connected; the pad already selected stays only while it is still
/// present, and a pad with no extended profile is never chosen over one with it.
static GCExtendedGamepad *NCLRActiveGamepad(GCController **outController) {
    NSArray<GCController *> *controllers = GCController.controllers;
    GCController *active = nil;
    if (@available(iOS 14.0, *)) {
        active = GCController.current;
    }
    if (active.extendedGamepad && [controllers containsObject:active]) {
        *outController = active;
        return active.extendedGamepad;
    }
    GCController *held = NCLRGamepadProfile.controller;
    if (held.extendedGamepad && [controllers containsObject:held]) {
        *outController = held;
        return held.extendedGamepad;
    }
    for (GCController *candidate in controllers) {
        if (candidate.extendedGamepad) {
            *outController = candidate;
            return candidate.extendedGamepad;
        }
    }
    *outController = nil;
    return nil;
}

static void NCLRRefreshGamepad(void) {
    if (NCLRGamepadSuspended ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;

    GCController *controller = nil;
    GCExtendedGamepad *profile = NCLRActiveGamepad(&controller);
    if (!profile) {
        // GameController can lose a Bluetooth pad for a moment while it rekeys.
        // Keep the last pad through that, but never keep one that has actually
        // disconnected: its handlers see nothing and the engine is not sampled.
        if (!NCLRGamepadProfile) return;
        BOOL gone = ![GCController.controllers containsObject:NCLRGamepadProfile.controller];
        NCLRGamepadMissTicks = gone ? 3 : NCLRGamepadMissTicks + 1;
        if (NCLRGamepadMissTicks >= 3) {
            NCLRLog(@"gamepad: no controller, the pad is released");
            NCLRDetachGamepad();
        }
        return;
    }
    NCLRGamepadMissTicks = 0;
    if (NCLRGamepadProfile != profile) {
        // A new pad, or the same one chosen again after a detach: its haptic
        // engine belongs to the old selection and cannot be reused.
        NCLRGamepadGeneration += 1;
        [NCLRPadHaptics stop];
        NCLRGamepadProfile.valueChangedHandler = nil;
        NCLRGamepadProfile = profile;
        horizon_ios_gamepad_device(NCLRGamepadFamilyForProfile(profile));
        NCLRLog(@"gamepad: %@ (%@), iOS remapping %@", controller.vendorName ?: @"Controller",
                controller.productCategory, profile.hasRemappedElements ? @"on" : @"off");
    }
    if (!profile.valueChangedHandler) {
        controller.handlerQueue = dispatch_get_main_queue();
        profile.valueChangedHandler = ^(GCExtendedGamepad *pad, GCControllerElement *element) {
            (void)element;
            NCLRSampleGamepad(pad);
        };
    }
    NCLRSampleGamepad(profile);
}

/// GameController posts this when the system makes another pad current (the
/// player picked one up): re-read the pad at once instead of waiting for the
/// watchdog. The notification exists from iOS 14, so the registration is
/// guarded; older systems keep the polling path only.
static void NCLRObserveGamepadCurrent(id target) {
    if (@available(iOS 14.0, *)) {
        [NSNotificationCenter.defaultCenter addObserver:target
                                              selector:@selector(gamepadBecameCurrent:)
                                                  name:GCControllerDidBecomeCurrentNotification
                                                object:nil];
    }
}

// GameController delivers the key to Horizon independently of UIKit. Claim
// the same Escape in UIKit so it does not reach iPadOS's pointer-release path.
@interface NCLRPadEscapeResponder : UIView
@property (nonatomic, strong) NSMutableSet<UIPress *> *gameEscapes;
@end

@implementation NCLRPadEscapeResponder
- (BOOL)canBecomeFirstResponder { return YES; }

- (NSSet<UIPress *> *)unhandledPresses:(NSSet<UIPress *> *)presses {
    NSMutableSet<UIPress *> *unhandled = [presses mutableCopy];
    UIKeyModifierFlags shortcuts = UIKeyModifierShift | UIKeyModifierControl |
                                   UIKeyModifierAlternate | UIKeyModifierCommand;
    for (UIPress *press in presses) {
        if (press.phase == UIPressPhaseBegan &&
            press.key.keyCode == UIKeyboardHIDUsageKeyboardEscape &&
            !(press.key.modifierFlags & shortcuts)) {
            if (!self.gameEscapes) self.gameEscapes = [NSMutableSet set];
            [self.gameEscapes addObject:press];
            NCLRLog(@"input: UIKit handled bare Escape in the iPad game window");
        }
        if ([self.gameEscapes containsObject:press]) {
            [unhandled removeObject:press];
            if (press.phase == UIPressPhaseEnded || press.phase == UIPressPhaseCancelled) {
                [self.gameEscapes removeObject:press];
            }
        }
    }
    return unhandled;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self unhandledPresses:presses];
    if (unhandled.count) [super pressesBegan:unhandled withEvent:event];
}

- (void)pressesChanged:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self unhandledPresses:presses];
    if (unhandled.count) [super pressesChanged:unhandled withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self unhandledPresses:presses];
    if (unhandled.count) [super pressesEnded:unhandled withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    NSSet<UIPress *> *unhandled = [self unhandledPresses:presses];
    if (unhandled.count) [super pressesCancelled:unhandled withEvent:event];
}
@end

@interface NCLRHardwareInput : NSObject {
@protected
    BOOL _leftDown;
    BOOL _rightDown;
    BOOL _middleDown;
    BOOL _leftLockout;
    BOOL _rightLockout;
    BOOL _middleLockout;
}
@property (nonatomic, strong) NCLRModernPhoneInputPolicy *modernPhoneInput;
@property (nonatomic, strong) GCKeyboard *keyboard;
@property (nonatomic, strong) GCMouse *mouse;
@property (nonatomic, strong) GCMouse *notifiedMouse;
@property (nonatomic, weak) GCMouse *disconnectedMouse;
@property (nonatomic, copy) NSArray *mouseObservers;
@property (nonatomic) NSUInteger rawMouseMoves;
@property (nonatomic) NSUInteger rawMouseButtons;
@property (nonatomic) NSUInteger rawMouseScrolls;
@property (nonatomic) NSUInteger gameMouseMoves;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *keysDown;
@property (nonatomic, strong) NSNumber *repeatKey;
@property (nonatomic, strong) NSTimer *keyRepeatTimer;
@property (nonatomic, assign) CFTimeInterval nextKeyRepeat;
@property (nonatomic, assign) BOOL capsLock;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, strong) NSTimer *watchdog;
@property (nonatomic, assign) NSInteger keyboardMissTicks;
@property (nonatomic, assign) NSInteger mouseMissTicks;
@property (nonatomic, assign) BOOL cursorReady;
@property (nonatomic, assign) CGPoint cursor;
@property (nonatomic, assign) BOOL phoneMouseCaptured;
@property (nonatomic, assign) BOOL loggedSuppressedPhoneTouch;
@property (nonatomic, assign) BOOL loggedPhoneMouseButton;
@property (nonatomic, assign) BOOL loggedPhoneGameClick;
@property (nonatomic) CFTimeInterval lastPhoneMouseButton;
@property (nonatomic) CFTimeInterval phoneMouseResumeAt;
@property (nonatomic, strong) NSHashTable<UITouch *> *phoneMouseContacts;
@property (nonatomic, strong) NSHashTable<UITouch *> *phoneFingerContacts;
@property (nonatomic, strong) UITouch *phoneUIKitButtonContact;
@property (nonatomic) UIEventButtonMask phoneUIKitButtons;
@property (nonatomic) UIEventButtonMask phoneRawButtonsSeen;
@property (nonatomic, weak) UIWindow *cursorWindow;
@property (nonatomic, weak) UIWindow *gamePointerWindow;
@property (nonatomic, weak) UIViewController<NCLRGamePointerLock> *pointerLockController;
@property (nonatomic, strong) NCLRPadEscapeResponder *padEscapeResponder;
@property (nonatomic, assign) BOOL mouseLook;
@property (nonatomic, assign) BOOL mouseInputActive;
@property (nonatomic, assign) BOOL virtualCursorVisible;
@property (nonatomic, assign) BOOL imeActive;
@property (nonatomic, assign) BOOL lockDesired;
@property (nonatomic, assign) BOOL lockHeld;
@property (nonatomic, assign) BOOL leftDown;
@property (nonatomic, assign) BOOL rightDown;
@property (nonatomic, assign) BOOL middleDown;
@property (nonatomic, assign) BOOL leftLockout;
@property (nonatomic, assign) BOOL rightLockout;
@property (nonatomic, assign) BOOL middleLockout;
@property (nonatomic, strong) NSTimer *buttonWatch;
/// Plays the engine's pending touch-control tick once per frame; nil when the
/// player turned touch haptics off.
@property (nonatomic, strong) NSTimer *hapticWatch;
@property (nonatomic, assign) BOOL touchHapticsEnabled;
/// The iOS 17/18 window-level touch bridge, when it is installed.
@property (nonatomic, strong) NCLRTouchForwarder *touchForwarder;
@property (nonatomic, weak) UIWindow *touchForwarderWindow;
@property (nonatomic, assign) BOOL touchBridgeLogged;
/// The transparent overlay window the bridge lives on, one level above the
/// game window: on iOS 17/18 even a window-level recognizer on the game window
/// itself receives no touches.
@property (nonatomic, strong) UIWindow *touchOverlayWindow;
+ (instancetype)shared;
- (void)startMouseObservation;
- (void)refreshMouseDevice;
- (NSString *)mouseDiagnostics;
- (void)start;
- (void)stop;
- (void)applyMotionDX:(float)deltaX dy:(float)deltaY;
- (void)handleHardwareMouseButton:(int)button pressed:(BOOL)pressed;
- (void)handlePointerEvent:(UIEvent *)event;
- (BOOL)consumePhoneMouseTouchEvent:(UIEvent *)event;
- (void)beginPhoneMouseCapture;
- (void)endPhoneMouseCapture;
- (BOOL)phoneUIKitButtonIsDown:(int)button;
- (BOOL)usesHardwareButtons;
- (void)publishMenuCursorInView:(UIView *)view;
- (void)setButton:(int)button down:(BOOL)down;
- (void)reconcileButtons;
- (void)reconcileButton:(int)button pressed:(BOOL)pressed lockout:(BOOL *)lockout;
- (void)releaseAllButtons;
- (void)refreshPointerLock;
- (void)requestPointerLock;
- (void)ensureTouchBridge;
- (void)ensureTouchBridgeOnWindow:(UIWindow *)window;
- (void)removeTouchBridge;
- (void)setTouchOverlayEnabled:(BOOL)enabled;
- (UIWindow *)keyWindowForPointer;
/// The phone's own tick under a touch control, as Horizon PE gives it: the
/// engine records the style, and this reads it each frame and plays it.
- (void)startTouchHaptics;
- (void)stopTouchHaptics;
- (void)hapticWatchTick:(NSTimer *)timer;
/// GameController reports key edges only, so a held text or navigation key
/// needs its own repeat: this starts one for `code`, and stops whichever was
/// running. Both are no-ops once the key has been released.
- (void)beginKeyRepeat:(NSNumber *)code;
- (void)stopKeyRepeat;
@end

// iPhone <=18 uses the input behavior shipped in build 202612060447.
// Its event, lifecycle, coordinate and button methods are isolated here.
@interface NCLRLegacyPhoneInput : NCLRHardwareInput
@property (nonatomic) BOOL legacyMenuUsesRelativeMotion;
@property (nonatomic) BOOL legacyMenuReceivedHover;
@property (nonatomic) UIEventButtonMask directMouseButtons;
@end

@implementation NCLRHardwareInput
+ (instancetype)shared {
    static NCLRHardwareInput *input;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class inputClass = NCLRCurrentInputRoute() == NCLRInputRouteLegacyPhone
            ? NCLRLegacyPhoneInput.class : NCLRHardwareInput.class;
        input = [[inputClass alloc] init];
    });
    return input;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _keysDown = [NSMutableSet set];
        _phoneMouseContacts = [NSHashTable weakObjectsHashTable];
        _phoneFingerContacts = [NSHashTable weakObjectsHashTable];
        if (NCLRCurrentInputRoute() == NCLRInputRouteModernPhone) {
            _modernPhoneInput = [NCLRModernPhoneInputPolicy new];
        }
    }
    return self;
}

- (void)startMouseObservation {
    if (self.mouseObservers) return;
    NSMutableArray *observers = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSNotificationName name in @[GCMouseDidConnectNotification, GCMouseDidBecomeCurrentNotification,
                                      GCMouseDidDisconnectNotification, UIApplicationDidBecomeActiveNotification]) {
        id token = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            NCLRHardwareInput *input = weakSelf;
            GCMouse *device = [note.object isKindOfClass:GCMouse.class] ? note.object : nil;
            if (device && [note.name isEqualToString:GCMouseDidDisconnectNotification]) {
                input.disconnectedMouse = device;
                if (input.notifiedMouse == device) input.notifiedMouse = nil;
                if (input.mouse == device) [input detachMouse];
            } else if (device) {
                input.notifiedMouse = device;
                if (input.disconnectedMouse == device) input.disconnectedMouse = nil;
            }
            if (input.running) [input refreshDevices];
            else [input refreshMouseDevice];
        }];
        [observers addObject:token];
    }
    self.mouseObservers = observers;
    [self refreshMouseDevice];
}

- (void)refreshMouseDevice {
    GCMouse *mouse = GCMouse.current;
    if (mouse == self.disconnectedMouse) mouse = nil;
    if (!mouse) mouse = self.notifiedMouse;
    if (!mouse) {
        for (GCMouse *listed in GCMouse.mice) {
            if (listed != self.disconnectedMouse) {
                mouse = listed;
                break;
            }
        }
    }
    self.mouseMissTicks = mouse ? 0 : self.mouseMissTicks + 1;
    GCMouse *wanted = mouse ?: (self.mouseMissTicks >= 3 ? nil : self.mouse);
    if (wanted == self.mouse && (!wanted.mouseInput || wanted.mouseInput.mouseMovedHandler)) return;
    [self detachMouse];
    self.mouse = wanted;
    [self attachMouse:wanted];
    NCLRLog(@"input: mouse bound=%d profile=%d notification=%d", wanted != nil, wanted.mouseInput != nil,
            wanted != nil && wanted == self.notifiedMouse);
}

- (NSString *)mouseDiagnostics {
    NSString *status = self.mouse.mouseInput.mouseMovedHandler ? @"已绑定" :
        (self.mouse ? @"已发现，等待输入接口" : @"未发现设备");
    NSString *routes[] = {@"iPhone 旧版", @"iPhone UIKit", @"iPadOS", @"默认"};
    return [NSString stringWithFormat:@"输入路径 %@\nGameController %@ · 辅助触控 %@\n原始回调 · 移动 %lu · 按键 %lu · 滚轮 %lu\n送入游戏 · 移动 %lu",
            routes[NCLRCurrentInputRoute()], status, UIAccessibilityIsAssistiveTouchRunning() ? @"开" : @"关",
            (unsigned long)self.rawMouseMoves, (unsigned long)self.rawMouseButtons,
            (unsigned long)self.rawMouseScrolls, (unsigned long)self.gameMouseMoves];
}

- (void)start {
    if (self.running) return;
    [self startMouseObservation];
    self.running = YES;
    NCLRGamepadSuspended = NO;
    self.gameMouseMoves = 0;
    self.loggedPhoneGameClick = NO;
    self.lastPhoneMouseButton = 0;
    self.phoneMouseResumeAt = 0;
    self.cursorWindow = nil;
    self.cursorReady = NO;
    [self.phoneMouseContacts removeAllObjects];
    [self.phoneFingerContacts removeAllObjects];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCKeyboardDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCKeyboardDidDisconnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCControllerDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCControllerDidDisconnectNotification object:nil];
    NCLRObserveGamepadCurrent(self);
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationDidEnterBackgroundNotification object:nil];
    // iPadOS grants and drops the pointer lock on its own (a system gesture, a
    // scene that stops qualifying, Escape): watch the real state instead of
    // assuming the lock follows our preference.
    [center addObserver:self selector:@selector(pointerLockStateChanged:)
                   name:UIPointerLockStateDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(windowBecameKey:)
                   name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(windowResignedKey:)
                   name:UIWindowDidResignKeyNotification object:nil];
    // UIKit can drop a device's handlers while the app is in the background or
    // while the system keyboard takes over. A slow tick reinstalls them even
    // when no connect notification arrives.
    self.watchdog = [NSTimer timerWithTimeInterval:1.0
                                            target:self
                                          selector:@selector(watchdogTick:)
                                          userInfo:nil
                                           repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.watchdog forMode:NSRunLoopCommonModes];
    // A click can change the pointer path mid-press (granting or dropping the
    // lock), and the system swallows the release with it; GameController gives
    // us no second edge. Poll the buttons so a lost release cannot leave the
    // game attacking forever; real edges still arrive first and are deduped.
    self.buttonWatch = [NSTimer timerWithTimeInterval:0.1
                                               target:self
                                             selector:@selector(buttonWatchTick:)
                                             userInfo:nil
                                              repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.buttonWatch forMode:NSRunLoopCommonModes];
    [self startTouchHaptics];
    [self refreshDevices];
    [NCLRVirtualMouse.shared start];
}

- (void)stop {
    if (!self.running) return;
    self.running = NO;
    [self.watchdog invalidate];
    self.watchdog = nil;
    [self.buttonWatch invalidate];
    self.buttonWatch = nil;
    [self stopTouchHaptics];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self removeTouchBridge];
    [NCLRVirtualMouse.shared stop];
    [self detachKeyboard:YES];
    NCLRStopGamepad();
    [self refreshPointerLock];
    self.imeActive = NO;
    horizon_ios_set_hardware_input(0, 0);
    self.cursorReady = NO;
}

/// The system made another pad current: read it now rather than at the next
/// watchdog tick, so the pad the player just picked up takes over at once.
- (void)gamepadBecameCurrent:(NSNotification *)note {
    (void)note;
    NCLRRunOnMain(^{ NCLRRefreshGamepad(); });
}

- (void)devicesChanged:(NSNotification *)note {
    if ([note.name isEqualToString:UIApplicationWillResignActiveNotification] ||
        [note.name isEqualToString:UIApplicationDidEnterBackgroundNotification]) {
        [self.modernPhoneInput updateGameView:nil overlayView:nil hidden:NO];
        // Leaving the app is another place a release never arrives; the game
        // must not keep mining behind the launcher.
        [self.touchForwarder cancelActiveTouches];
        // A held key's repeat must go with the key itself: the keys are released
        // below, and the timer would otherwise fire once before it noticed.
        [self stopKeyRepeat];
        [self releaseAllButtons];
        for (NSNumber *code in self.keysDown) {
            if (NCLRHardwareGameActive) {
                horizon_ios_hardware_key(code.unsignedShortValue, 0, 0, 0);
            }
        }
        [self.keysDown removeAllObjects];
        NCLRStopGamepad();
    } else if ([note.name isEqualToString:UIApplicationDidBecomeActiveNotification]) {
        NCLRGamepadSuspended = NO;
    }
    __weak typeof(self) weakSelf = self;
    NCLRRunOnMain(^{ [weakSelf refreshDevices]; });
}

- (void)watchdogTick:(NSTimer *)timer {
    (void)timer;
    [self refreshDevices];
}

- (void)refreshDevices {
    if (!self.running) return;
    NCLRRestoreVisibleKeyWindow();
    [self ensureTouchBridge];
    // Another path to the pad: the device watchdog runs even when the pad's
    // own timer is delayed by a long frame or a screen transition.
    [NCLRVirtualMouse.shared attach];
    [NCLRMenuWheel.shared refresh];
    GCKeyboard *keyboard = GCKeyboard.coalescedKeyboard;
    self.keyboardMissTicks = keyboard ? 0 : self.keyboardMissTicks + 1;
    // A Bluetooth device can briefly drop off GameController while it rekeys.
    // Keep the last device and its handlers for a few watchdog ticks so a
    // transient miss does not flap the touch controls or the mouse capture.
    GCKeyboard *wantedKeyboard = keyboard ?: (self.keyboardMissTicks >= 3 ? nil : self.keyboard);
    if (wantedKeyboard != self.keyboard ||
        (wantedKeyboard && wantedKeyboard.keyboardInput.keyChangedHandler == nil)) {
        [self detachKeyboard:YES];
        self.keyboard = wantedKeyboard;
        [self attachKeyboard:wantedKeyboard];
    }
    [self refreshMouseDevice];
    NCLRRefreshGamepad();
    BOOL hasKeyboard = self.keyboard != nil;
    BOOL hasMouse = self.mouse != nil;
    horizon_ios_set_hardware_input((hasKeyboard || hasMouse) ? 1 : 0, hasMouse ? 1 : 0);
    horizon_ios_set_keyboard_connected(hasKeyboard ? 1 : 0);
    // With no GCMouse, AssistiveTouch or an iPad trackpad is the pointer: its
    // UIKit contacts become the mouse. With one attached, GameController sends it.
    horizon_ios_set_indirect_pointer_as_mouse(hasMouse ? 0 : 1);
    [self refreshPointerLock];
    [self reconcileButtons];
}

- (UIWindow *)keyWindowForPointer {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.hidden || candidate.alpha < 0.01 || !candidate.userInteractionEnabled) continue;
            if (candidate.isKeyWindow) return candidate;
        if (!fallback && candidate.canBecomeKeyWindow) fallback = candidate;
        }
    }
    return fallback;
}

- (void)removeTouchBridge {
    [self setTouchOverlayEnabled:NO];
    self.touchForwarder = nil;
    self.touchForwarderWindow = nil;
    self.touchOverlayWindow = nil;
}

- (void)setTouchOverlayEnabled:(BOOL)enabled {
    if (!enabled) [self.touchForwarder cancelActiveTouches];
    self.touchOverlayWindow.hidden = !enabled || self.touchForwarder == nil;
}

/// Installs the bridge on one window: both the key-window notification (with
/// the window UIKit just named) and the watchdog (whatever the scene list
/// reports) use it, so a window created a moment ago does not depend on the
/// scene list catching up.
- (void)ensureTouchBridgeOnWindow:(UIWindow *)window {
    if (!NCLRHardwareGameActive || !NCLRNeedsTouchBridge()) return;
    if (!window || window.hidden || window.alpha < 0.01) {
        static BOOL logged;
        if (!logged && self.running) {
            logged = YES;
            NCLRLog(@"touch bridge: no visible window yet");
        }
        return;
    }
    if ([window.rootViewController isKindOfClass:UIAlertController.class]) return;
    // The launcher has its own UIWindow; only winit's game window
    // (WinitUIWindow) needs the bridge. Installing it on the launcher window
    // made "start game" and every toggle/button dead, because the recognizer
    // cancelled the launcher's taps.
    if (![NSStringFromClass(window.class) containsString:@"Winit"]) return;
    UIView *game = window.rootViewController.view;
    UIWindowScene *scene = window.windowScene;
    if (!game || !scene) return;
    if (self.touchForwarderWindow == window && self.touchForwarder.gameView == game) {
        return;
    }

    // Some iOS versions never deliver fingers to the winit window. Receive
    // them in a plain UIKit window and convert to the game view's coordinates.
    [self removeTouchBridge];
    UIWindow *overlay = [[NCLRTouchOverlayWindow alloc] initWithWindowScene:scene];
    overlay.windowLevel = UIWindowLevelNormal + 1;
    overlay.backgroundColor = UIColor.clearColor;
    UIViewController *root = [NCLRTouchOverlayController new];
    NCLRTouchForwarder *forwarder = [[NCLRTouchForwarder alloc] initWithFrame:window.bounds];
    forwarder.gameView = game;
    forwarder.mouseContacts = self.phoneMouseContacts;
    forwarder.sharedMouseContacts = self.phoneMouseContacts;
    root.view = forwarder;
    overlay.rootViewController = root;
    self.touchOverlayWindow = overlay;
    self.touchForwarder = forwarder;
    self.touchForwarderWindow = window;
    window.userInteractionEnabled = YES;
    game.userInteractionEnabled = YES;
    game.multipleTouchEnabled = YES;
    [self setTouchOverlayEnabled:YES];
    // A finger that lands while the game window is still not key must make it
    // key; `horizon_ios_touch` drops the event when winit has no key window.
    if (!window.isKeyWindow) [window makeKeyWindow];
    if (!self.touchBridgeLogged) {
        self.touchBridgeLogged = YES;
        NCLRLog(@"touch bridge: iOS %ld legacy=%d target=%@(overlay) viewClass=%@ key=%d",
                (long)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                NCLRLegacyTouchDispatch(),
                NSStringFromClass(overlay.class),
                NSStringFromClass(game.class), window.isKeyWindow);
    }
}

- (void)ensureTouchBridge {
    [self ensureTouchBridgeOnWindow:[self keyWindowForPointer]];
}

- (void)pointerLockStateChanged:(NSNotification *)note {
    (void)note;
    // The system drops the lock by itself (its own release gesture, a scene
    // that stops qualifying). Re-derive what we hide and heal any button the
    // path change swallowed; the next click asks for the lock again.
    [self refreshPointerLock];
}

- (void)windowBecameKey:(NSNotification *)note {
    [self ensureTouchBridgeOnWindow:note.object];
    [self refreshPointerLock];
}

- (void)windowResignedKey:(NSNotification *)note {
    if (note.object == self.gamePointerWindow) [self refreshPointerLock];
}

- (void)buttonWatchTick:(NSTimer *)timer {
    (void)timer;
    [self refreshPointerLock];
    [self reconcileButtons];
    if (NCLRGamepadProfile && NCLRHardwareGameActive) {
        [NCLRPadHaptics playPendingPulseForPad:NCLRGamepadProfile
                                    generation:NCLRGamepadGeneration];
    } else {
        // No pad can play a pulse now: take it so it cannot fire later on a pad
        // that was not the one it was meant for.
        (void)horizon_ios_take_rumble();
    }
    [NCLRVirtualMouse.shared attach];
}

- (void)startTouchHaptics {
    [self stopTouchHaptics];
    // The keymap may say `touchHaptics: false`; it is read at each game start,
    // like the touch layout itself.
    self.touchHapticsEnabled = NCLRTouchHapticsPreference();
    if (!self.touchHapticsEnabled) return;
    self.hapticWatch = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                               target:self
                                             selector:@selector(hapticWatchTick:)
                                             userInfo:nil
                                              repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.hapticWatch forMode:NSRunLoopCommonModes];
}

- (void)stopTouchHaptics {
    [self.hapticWatch invalidate];
    self.hapticWatch = nil;
    // A tick nobody will play must not fire after the controls are gone.
    (void)horizon_ios_take_touch_haptic();
}

/// One play per frame: a press queues a style and this answers it. The
/// generators are made per tick, as Horizon PE does, so a tick lands at once
/// instead of after a generator has to wake up.
- (void)hapticWatchTick:(NSTimer *)timer {
    (void)timer;
    uint32_t style = horizon_ios_take_touch_haptic();
    if (style == 0) return;
    if (!NCLRHardwareGameActive || self.imeActive ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    switch (style) {
        case 1:
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium]
                impactOccurred];
            break;
        case 2: {
            UISelectionFeedbackGenerator *selection = [[UISelectionFeedbackGenerator alloc] init];
            [selection selectionChanged];
            break;
        }
        case 3:
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleRigid]
                impactOccurred];
            break;
        default:
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight]
                impactOccurred];
            break;
    }
}

- (void)updatePadEscapeResponderInView:(UIView *)view {
    NCLRPadEscapeResponder *responder = self.padEscapeResponder;
    if (responder.superview != view) {
        [responder resignFirstResponder];
        [responder removeFromSuperview];
        self.padEscapeResponder = nil;
        if (view) {
            responder = [[NCLRPadEscapeResponder alloc] initWithFrame:CGRectZero];
            [view addSubview:responder];
            self.padEscapeResponder = responder;
        }
    }
    if (view && !responder.isFirstResponder) [responder becomeFirstResponder];
}

- (void)refreshPointerLock {
    UIWindow *window = [self keyWindowForPointer];
    UIWindowScene *scene = window.windowScene;
    BOOL focused = self.running && NCLRHardwareGameActive && window.isKeyWindow &&
        [NSStringFromClass(window.class) containsString:@"Winit"] &&
        scene.activationState == UISceneActivationStateForegroundActive &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        !window.rootViewController.presentedViewController;
    UIWindow *gameWindow = focused ? window : nil;
    BOOL active = focused && self.mouse != nil && !self.imeActive;
    BOOL padHandlesEscape = active && NCLRCurrentInputRoute() == NCLRInputRoutePad &&
        self.keyboard.keyboardInput.keyChangedHandler != nil;
    [self updatePadEscapeResponderInView:
        padHandlesEscape ? gameWindow.rootViewController.view : nil];
    BOOL mouseLook = active && horizon_ios_pointer_hidden() != 0;
    BOOL windowChanged = gameWindow != self.gamePointerWindow;
    if (!active || windowChanged) [self endPhoneMouseCapture];
    BOOL phone = NCLRUsesPhoneMouseCapture();
    // Legacy iPhone uses a software cursor. Modern iPhone has its own policy
    // on the same UIKit transport used by iPad.
    BOOL desired = !phone && active && (NCLRMouseCursorStyleValue != NCLRMouseCursorSystem || mouseLook);
    if (self.modernPhoneInput) {
        desired = active && [self.modernPhoneInput wantsPointerLockForMouseLook:mouseLook];
    }
    UIPointerLockState *systemLock = active ? scene.pointerLockState : nil;
    BOOL held = !phone && systemLock.isLocked;
    // The transparent touch window can own the visible pointer even while
    // the game requests a lock. Hide it on both hit-test surfaces in look mode.
    BOOL hideModernPointer = active && (mouseLook || (held && NCLRMouseCursorStyleValue != NCLRMouseCursorSystem));
    BOOL requestChanged = windowChanged || desired != self.lockDesired;
    BOOL inputChanged = windowChanged || mouseLook != self.mouseLook || active != self.mouseInputActive;
    BOOL heldChanged = held != self.lockHeld;

    self.gamePointerWindow = gameWindow;
    self.lockDesired = desired;
    self.lockHeld = held;
    self.mouseLook = mouseLook;
    self.mouseInputActive = active;
    if (gameWindow && gameWindow != self.cursorWindow) {
        self.cursorWindow = gameWindow;
        self.cursorReady = NO;
    }
    UIView *overlayView = active && !self.touchOverlayWindow.hidden ? self.touchForwarder : nil;
    [self.modernPhoneInput updateGameView:active ? gameWindow.rootViewController.view : nil
                            overlayView:overlayView hidden:hideModernPointer];
    BOOL gameCursor = focused && !self.imeActive &&
        (NCLRVirtualMouseMode || (phone ? self.phoneMouseCaptured : held));
    BOOL cursorChanged = gameCursor != self.virtualCursorVisible;
    self.virtualCursorVisible = gameCursor;
    if (!requestChanged && !heldChanged && !inputChanged && !cursorChanged) return;
    if (inputChanged || !phone) [self releaseAllButtons];
    if (active && gameCursor && !mouseLook) {
        [self publishMenuCursorInView:gameWindow.rootViewController.view];
    }
    horizon_ios_set_locked_mouse_cursor(gameCursor ? 1 : 0);
    if (requestChanged) [self requestPointerLock];
    NCLRLog(@"pointer: capture=%d request=%d locked=%d look=%d gameCursor=%d available=%d padEscape=%d virtual=%d",
            self.phoneMouseCaptured, desired, held, mouseLook, gameCursor,
            systemLock != nil, self.padEscapeResponder.isFirstResponder, NCLRVirtualMouseMode);
}

- (void)requestPointerLock {
    UIViewController<NCLRGamePointerLock> *previous = self.pointerLockController;
    UIViewController<NCLRGamePointerLock> *controller =
        (UIViewController<NCLRGamePointerLock> *)self.gamePointerWindow.rootViewController;
    self.pointerLockController = controller;
    NCLRPointerLockWanted = self.lockDesired;
    if (previous != controller) {
        [previous nclrSetPointerLockWanted:NO];
        [previous setNeedsUpdateOfPrefersPointerLocked];
    }
    [controller nclrSetPointerLockWanted:self.lockDesired];
    [controller setNeedsUpdateOfPrefersPointerLocked];
    [self.touchOverlayWindow.rootViewController setNeedsUpdateOfPrefersPointerLocked];
}

- (BOOL)usesHardwareButtons {
    if (!self.mouseInputActive) return NO;
    return NCLRUsesPhoneMouseCapture() ? self.phoneMouseCaptured : (self.lockHeld || self.mouseLook);
}

- (BOOL)phoneUIKitButtonIsDown:(int)button {
    UIEventButtonMask mask = UIEventButtonMaskForButtonNumber(button + 1);
    return (self.phoneUIKitButtons & mask) && !(self.phoneRawButtonsSeen & mask);
}

- (void)reconcileButtons {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    GCMouse *mouse = self.mouse;
    if (!mouse) {
        [self setButton:0 down:NO];
        [self setButton:1 down:NO];
        [self setButton:2 down:NO];
        self.leftLockout = NO;
        self.rightLockout = NO;
        self.middleLockout = NO;
        return;
    }
    if (![self usesHardwareButtons]) {
        if (!mouse.mouseInput.leftButton.isPressed) self.leftLockout = NO;
        if (!mouse.mouseInput.rightButton.isPressed) self.rightLockout = NO;
        if (!mouse.mouseInput.middleButton.isPressed) self.middleLockout = NO;
        return;
    }
    [self reconcileButton:0 pressed:mouse.mouseInput.leftButton.isPressed || [self phoneUIKitButtonIsDown:0]
                  lockout:&_leftLockout];
    [self reconcileButton:1 pressed:mouse.mouseInput.rightButton.isPressed || [self phoneUIKitButtonIsDown:1]
                  lockout:&_rightLockout];
    [self reconcileButton:2 pressed:mouse.mouseInput.middleButton.isPressed || [self phoneUIKitButtonIsDown:2]
                  lockout:&_middleLockout];
}

/// One button's polled state. A lockout means the pointer path changed mid-press
/// (granting or dropping the lock): we already told the game it came up, so the
/// physical button stays out of the game until the finger/mouse really does
/// let go, instead of silently pressing it again and wedging a mining latch.
- (void)reconcileButton:(int)button pressed:(BOOL)pressed lockout:(BOOL *)lockout {
    if (*lockout) {
        if (pressed) return;
        *lockout = NO;
    }
    [self setButton:button down:pressed];
}

/// The pointer path is about to change: release every button now, and keep the
/// physically-held ones suppressed until they are released for real.
- (void)releaseAllButtons {
    self.phoneUIKitButtons = 0;
    self.phoneUIKitButtonContact = nil;
    GCMouse *mouse = self.mouse;
    if (mouse) {
        BOOL phone = NCLRUsesPhoneMouseCapture();
        self.leftLockout = mouse.mouseInput.leftButton.isPressed && (!phone || self.leftDown || self.leftLockout);
        self.rightLockout = mouse.mouseInput.rightButton.isPressed && (!phone || self.rightDown || self.rightLockout);
        self.middleLockout = mouse.mouseInput.middleButton.isPressed && (!phone || self.middleDown || self.middleLockout);
    }
    [self setButton:0 down:NO];
    [self setButton:1 down:NO];
    [self setButton:2 down:NO];
}

- (void)setButton:(int)button down:(BOOL)down {
    if (down && UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    BOOL *slot = NULL;
    switch (button) {
        case 0: slot = &_leftDown; break;
        case 1: slot = &_rightDown; break;
        case 2: slot = &_middleDown; break;
        default: return;
    }
    if (*slot == down) return;
    *slot = down;
    if (NCLRHardwareGameActive && GCMouse.mice.count == 0) {
        if (self.phoneMouseCaptured && !self.mouseLook) {
            [self publishMenuCursorInView:self.gamePointerWindow.rootViewController.view];
            if (down && !self.loggedPhoneGameClick) {
                self.loggedPhoneGameClick = YES;
                NCLRLog(@"input: iPhone menu click button=%d at %.1f,%.1f", button, self.cursor.x, self.cursor.y);
            }
        }
        horizon_ios_hardware_mouse_button(button, down ? 1 : 0);
    }
    if (!NCLRUsesPhoneMouseCapture() && !down && self.lockDesired && !self.lockHeld) {
        // A click is the user gesture iPadOS wants before it grants back a lock
        // it dropped, and the field rule is to ask on the release: asking on
        // the press flips the pointer path in the middle of the click and
        // strands its release on the other one.
        [self requestPointerLock];
    }
}

- (uint8_t)modifiersForInput:(GCKeyboardInput *)input {
    GCControllerButtonInput *leftShift = [input buttonForKeyCode:GCKeyCodeLeftShift];
    GCControllerButtonInput *rightShift = [input buttonForKeyCode:GCKeyCodeRightShift];
    GCControllerButtonInput *leftControl = [input buttonForKeyCode:GCKeyCodeLeftControl];
    GCControllerButtonInput *rightControl = [input buttonForKeyCode:GCKeyCodeRightControl];
    GCControllerButtonInput *leftAlt = [input buttonForKeyCode:GCKeyCodeLeftAlt];
    GCControllerButtonInput *rightAlt = [input buttonForKeyCode:GCKeyCodeRightAlt];
    GCControllerButtonInput *leftCommand = [input buttonForKeyCode:GCKeyCodeLeftGUI];
    GCControllerButtonInput *rightCommand = [input buttonForKeyCode:GCKeyCodeRightGUI];
    BOOL shift = leftShift.isPressed || rightShift.isPressed;
    BOOL control = leftControl.isPressed || rightControl.isPressed;
    BOOL alternate = leftAlt.isPressed || rightAlt.isPressed;
    BOOL command = leftCommand.isPressed || rightCommand.isPressed;
    return (shift ? 1 : 0) | (control ? 2 : 0) | (alternate ? 4 : 0) |
           (command ? 8 : 0) | (self.capsLock ? 16 : 0);
}

- (void)attachKeyboard:(GCKeyboard *)keyboard {
    // Horizon PE: UIKit's UIKey presses on winit's view are the keyboard, so the
    // shell must not install a second owner -- two owners made a key depend on
    // which one arrived first. The body stays for the pointer/IME paths below.
    (void)keyboard;
    return;
    if (!keyboard) return;
    keyboard.handlerQueue = dispatch_get_main_queue();
    __weak typeof(self) weakSelf = self;
    keyboard.keyboardInput.keyChangedHandler =
        ^(GCKeyboardInput *input, GCControllerButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
        (void)key;
        NCLRRunOnMain(^{
            NCLRHardwareInput *strongSelf = weakSelf;
            if (!strongSelf || !NCLRHardwareGameActive ||
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
            if (keyCode == GCKeyCodeCapsLock && pressed) {
                strongSelf.capsLock = !strongSelf.capsLock;
            }
            uint8_t modifiers = [strongSelf modifiersForInput:input];
            NSNumber *code = @(keyCode);
            BOOL repeat = pressed && [strongSelf.keysDown containsObject:code];
            if (pressed) {
                [strongSelf.keysDown addObject:code];
                // GameController reports button edges. UIKit's presses repeat
                // while held, so reproduce that behavior for text/navigation
                // keys while retaining the existing physical-key transport.
                BOOL repeatable = (keyCode >= 0x04 && keyCode <= 0x38 && keyCode != 0x29) ||
                                  (keyCode >= 0x4A && keyCode <= 0x52) ||
                                  (keyCode >= 0x54 && keyCode <= 0x63);
                if (repeatable && !repeat && !strongSelf.imeActive) {
                    [strongSelf beginKeyRepeat:code];
                }
            } else {
                [strongSelf.keysDown removeObject:code];
                if ([strongSelf.repeatKey isEqual:code]) [strongSelf stopKeyRepeat];
            }
            horizon_ios_hardware_key((uint16_t)keyCode, pressed ? 1 : 0, repeat ? 1 : 0, modifiers);
        });
    };
}

- (void)stopKeyRepeat {
    [self.keyRepeatTimer invalidate];
    self.keyRepeatTimer = nil;
    self.repeatKey = nil;
    self.nextKeyRepeat = 0.0;
}

- (void)beginKeyRepeat:(NSNumber *)code {
    [self stopKeyRepeat];
    self.repeatKey = code;
    self.nextKeyRepeat = CACurrentMediaTime() + 0.4;
    __weak typeof(self) weakSelf = self;
    self.keyRepeatTimer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        NCLRHardwareInput *input = weakSelf;
        if (!input) {
            [timer invalidate];
            return;
        }
        NSNumber *key = input.repeatKey;
        if (!key || !input.keyboard || !input.running || !NCLRHardwareGameActive || input.imeActive ||
            UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
            ![input.keysDown containsObject:key]) {
            [input stopKeyRepeat];
            return;
        }
        UIWindow *window = [input keyWindowForPointer];
        if (!window.isKeyWindow || ![NSStringFromClass(window.class) containsString:@"Winit"] ||
            window.rootViewController.presentedViewController) {
            [input stopKeyRepeat];
            return;
        }
        CFTimeInterval now = CACurrentMediaTime();
        if (now < input.nextKeyRepeat) return;
        // Do not catch up missed repeats after a busy frame or system pause.
        input.nextKeyRepeat = now + 0.05;
        uint8_t modifiers = [input modifiersForInput:input.keyboard.keyboardInput];
        horizon_ios_hardware_key((uint16_t)key.unsignedIntegerValue, 1, 1, modifiers);
    }];
    [NSRunLoop.mainRunLoop addTimer:self.keyRepeatTimer forMode:NSRunLoopCommonModes];
}

- (void)detachKeyboard:(BOOL)releaseKeys {
    [self stopKeyRepeat];
    GCKeyboard *keyboard = self.keyboard;
    if (keyboard) {
        keyboard.keyboardInput.keyChangedHandler = nil;
    }
    self.keyboard = nil;
    if (releaseKeys) {
        for (NSNumber *code in self.keysDown) {
            horizon_ios_hardware_key((uint16_t)code.unsignedIntegerValue, 0, 0, 0);
        }
    }
    [self.keysDown removeAllObjects];
    self.capsLock = NO;
}

- (void)handleHardwareMouseButton:(int)button pressed:(BOOL)pressed {
    NCLRRunOnMain(^{
        self.rawMouseButtons++;
        if (!self.running) return;
        [self refreshPointerLock];
        if (NCLRUsesPhoneMouseCapture()) {
            self.lastPhoneMouseButton = CACurrentMediaTime();
            self.phoneRawButtonsSeen |= UIEventButtonMaskForButtonNumber(button + 1);
        }
        if (pressed && NCLRUsesPhoneMouseCapture() && !self.loggedPhoneMouseButton) {
            self.loggedPhoneMouseButton = YES;
            NCLRLog(@"input: GameController reported iPhone mouse button %d", button);
        }
        if (pressed) [self beginPhoneMouseCapture];
        BOOL *lockout = button == 0 ? &self->_leftLockout : button == 1 ? &self->_rightLockout : &self->_middleLockout;
        if ([self usesHardwareButtons]) {
            [self reconcileButton:button pressed:pressed lockout:lockout];
        } else if (!pressed) {
            *lockout = NO;
        }
    });
}

- (void)attachMouse:(GCMouse *)mouse {
    // Horizon PE: GCMouse motion and buttons reach the game through winit's own
    // handlers, so the shell installs none (see attachKeyboard).
    (void)mouse;
    return;
    if (!mouse) return;
    mouse.handlerQueue = dispatch_get_main_queue();
    __weak GCMouse *boundMouse = mouse;
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *input, float deltaX, float deltaY) {
        (void)input;
        // GameController calls this on the main queue at the mouse's report
        // rate. Passing each report straight on lets the game's own accumulator
        // feed one turn per frame; batching here added a queue hop and made the
        // view move in steps.
        NCLRHardwareInput *bridge = NCLRHardwareInput.shared;
        if (!boundMouse || bridge.mouse != boundMouse) return;
        if (bridge.rawMouseMoves++ == 0) {
            NCLRLog(@"input: first raw GCMouse motion dx=%.2f dy=%.2f", deltaX, deltaY);
        }
        if (bridge.running) [bridge applyMotionDX:deltaX dy:deltaY];
    };
    mouse.mouseInput.leftButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRHardwareInput *bridge = NCLRHardwareInput.shared;
        if (boundMouse && bridge.mouse == boundMouse) [bridge handleHardwareMouseButton:0 pressed:pressed];
    };
    mouse.mouseInput.rightButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRHardwareInput *bridge = NCLRHardwareInput.shared;
        if (boundMouse && bridge.mouse == boundMouse) [bridge handleHardwareMouseButton:1 pressed:pressed];
    };
    mouse.mouseInput.middleButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRHardwareInput *bridge = NCLRHardwareInput.shared;
        if (boundMouse && bridge.mouse == boundMouse) [bridge handleHardwareMouseButton:2 pressed:pressed];
    };
    // The scroll wheel arrives as raw axes: vertical motion rides the first
    // axis with the sign flipped, horizontal motion the second. The game reads
    // a positive delta as a scroll up, so negate the vertical axis here.
    mouse.mouseInput.scroll.valueChangedHandler =
        ^(GCControllerDirectionPad *pad, float xValue, float yValue) {
        (void)pad;
        float horizontal = yValue;
        float vertical = -xValue;
        if (horizontal == 0.0f && vertical == 0.0f) return;
        NCLRRunOnMain(^{
            NCLRHardwareInput *input = NCLRHardwareInput.shared;
            if (!boundMouse || input.mouse != boundMouse) return;
            input.rawMouseScrolls++;
            if (input.mouseInputActive && input.gamePointerWindow.isKeyWindow) {
                [input beginPhoneMouseCapture];
                if (NCLRUsesPhoneMouseCapture() && !input.phoneMouseCaptured) return;
                horizon_ios_hardware_mouse_scroll(horizontal, vertical);
            }
        });
    };
    if (!NCLRUsesPhoneMouseCapture()) self.cursorReady = NO;
    [self reconcileButtons];
}

- (void)detachMouse {
    GCMouse *mouse = self.mouse;
    if (mouse) {
        mouse.mouseInput.mouseMovedHandler = nil;
        mouse.mouseInput.leftButton.pressedChangedHandler = nil;
        mouse.mouseInput.rightButton.pressedChangedHandler = nil;
        mouse.mouseInput.middleButton.pressedChangedHandler = nil;
        mouse.mouseInput.scroll.valueChangedHandler = nil;
    }
    self.mouse = nil;
    for (int button = 0; button < 3; button++) {
        [self setButton:button down:NO];
    }
    self.leftLockout = NO;
    self.rightLockout = NO;
    self.middleLockout = NO;
    if (!NCLRUsesPhoneMouseCapture()) self.cursorReady = NO;
    self.loggedPhoneMouseButton = NO;
    self.phoneRawButtonsSeen = 0;
    self.phoneUIKitButtons = 0;
    self.phoneUIKitButtonContact = nil;
    self.lastPhoneMouseButton = 0;
    [self endPhoneMouseCapture];
}

- (void)publishMenuCursorInView:(UIView *)view {
    if (!view || CGRectIsEmpty(view.bounds)) return;
    CGRect bounds = view.bounds;
    CGFloat scale = MAX(1.0, view.contentScaleFactor);
    if (!self.cursorReady) {
        self.cursor = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
        self.cursorReady = YES;
    }
    self.cursor = CGPointMake(
        MAX(CGRectGetMinX(bounds), MIN(CGRectGetMaxX(bounds) - 1.0 / scale, self.cursor.x)),
        MAX(CGRectGetMinY(bounds), MIN(CGRectGetMaxY(bounds) - 1.0 / scale, self.cursor.y)));
    if (GCMouse.mice.count > 0) return;
    horizon_ios_hardware_mouse_position((self.cursor.x - CGRectGetMinX(bounds)) * scale,
                                        (self.cursor.y - CGRectGetMinY(bounds)) * scale);
}

- (void)applyMotionDX:(float)deltaX dy:(float)deltaY {
    if (!self.mouse || !isfinite(deltaX) || !isfinite(deltaY) ||
        (deltaX == 0 && deltaY == 0)) return;
    if (!self.imeActive && (!self.mouseInputActive || (horizon_ios_pointer_hidden() != 0) != self.mouseLook)) {
        [self refreshPointerLock];
    }
    if (!self.mouseInputActive || !self.gamePointerWindow.isKeyWindow) return;
    BOOL resumedPhoneMouse = NCLRUsesPhoneMouseCapture() && !self.phoneMouseCaptured;
    [self beginPhoneMouseCapture];
    if (NCLRUsesPhoneMouseCapture() && !self.phoneMouseCaptured) return;
    if (!self.mouseLook && !self.phoneMouseCaptured && !self.lockHeld) return;
    if (self.gameMouseMoves++ == 0) {
        NCLRLog(@"input: first GCMouse motion sent to game (look=%d locked=%d)", self.mouseLook, self.lockHeld);
    }
    if (self.mouseLook) {
        double dx = NCLRMouseSwapAxes ? deltaY : deltaX;
        double dy = -(NCLRMouseSwapAxes ? deltaX : deltaY);
        if (NCLRMouseInvertX) dx = -dx;
        if (NCLRMouseInvertY) dy = -dy;
        horizon_ios_hardware_mouse_delta(dx * NCLRMouseSensitivity, dy * NCLRMouseSensitivity);
    } else {
        // An absolute position alone does not notify Horizon that real mouse
        // input resumed after a finger put the engine back in touch mode.
        if (resumedPhoneMouse) horizon_ios_hardware_mouse_delta(deltaX, -(double)deltaY);
        UIView *view = self.gamePointerWindow.rootViewController.view;
        if (!self.cursorReady) [self publishMenuCursorInView:view];
        self.cursor = CGPointMake(self.cursor.x + deltaX, self.cursor.y - deltaY);
        [self publishMenuCursorInView:view];
    }
}

- (void)beginPhoneMouseCapture {
    if (!NCLRUsesPhoneMouseCapture() || self.phoneMouseCaptured || !self.mouseInputActive) return;
    if (self.phoneFingerContacts.count || CACurrentMediaTime() < self.phoneMouseResumeAt) return;
    self.phoneMouseCaptured = YES;
    [self.touchForwarder cancelActiveTouches];
    [NCLRVirtualMouse.shared stop];
    horizon_ios_set_locked_mouse_cursor(1);
    if (!self.mouseLook) [self publishMenuCursorInView:self.gamePointerWindow.rootViewController.view];
    NCLRLog(@"input: iPhone game mouse captured from GameController");
}

- (void)endPhoneMouseCapture {
    if (!self.phoneMouseCaptured) return;
    self.phoneMouseCaptured = NO;
    self.loggedSuppressedPhoneTouch = NO;
    horizon_ios_set_locked_mouse_cursor(0);
    NCLRLog(@"input: iPhone game mouse released");
}

- (BOOL)consumePhoneMouseTouchEvent:(UIEvent *)event {
    if (!NCLRUsesPhoneMouseCapture() || !self.mouse || event.type != UIEventTypeTouches) return NO;
    [self refreshPointerLock];
    if (!self.mouseInputActive || event.allTouches.count == 0) return NO;

    CFTimeInterval now = CACurrentMediaTime();
    GCMouseInput *mouse = self.mouse.mouseInput;
    BOOL physicalButton = mouse.leftButton.isPressed || mouse.rightButton.isPressed || mouse.middleButton.isPressed;
    BOOL recentButton = self.lastPhoneMouseButton > 0 && now - self.lastPhoneMouseButton < 0.06;
    BOOL onlyMouseContacts = YES;
    BOOL fingerBegan = NO;
    BOOL buttonChanged = NO;
    for (UITouch *touch in event.allTouches) {
        UIWindow *window = touch.window ?: touch.view.window;
        if (!window || (window != self.gamePointerWindow && window != self.touchOverlayWindow)) {
            onlyMouseContacts = NO;
            continue;
        }
        BOOL ended = touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled;
        BOOL belongsToMouse = [self.phoneMouseContacts containsObject:touch];
        if (touch.phase == UITouchPhaseBegan) {
            BOOL pointer = touch.type == UITouchTypeIndirectPointer ||
                (touch.type == UITouchTypeDirect && event.buttonMask != 0 && event.allTouches.count == 1);
            BOOL duplicateTap = touch.type == UITouchTypeDirect && event.allTouches.count == 1 &&
                (physicalButton || recentButton || self.phoneUIKitButtons != 0);
            belongsToMouse = pointer || duplicateTap;
            if (belongsToMouse) {
                [self.phoneMouseContacts addObject:touch];
                if (pointer && !self.phoneUIKitButtonContact) {
                    self.phoneUIKitButtonContact = touch;
                    self.phoneUIKitButtons = event.buttonMask ?: UIEventButtonMaskPrimary;
                    buttonChanged = YES;
                }
            } else if (touch.type == UITouchTypeDirect || touch.type == UITouchTypePencil) {
                [self.phoneFingerContacts addObject:touch];
                fingerBegan = YES;
            }
        }
        if (ended) {
            if (touch == self.phoneUIKitButtonContact) {
                self.phoneUIKitButtonContact = nil;
                self.phoneUIKitButtons = 0;
                buttonChanged = YES;
            }
            if ([self.phoneFingerContacts containsObject:touch]) {
                [self.phoneFingerContacts removeObject:touch];
                self.phoneMouseResumeAt = now + 0.20;
            }
        }
        if (!belongsToMouse) onlyMouseContacts = NO;
    }
    if (fingerBegan) {
        self.phoneMouseResumeAt = now + 0.20;
        if (self.phoneMouseCaptured) {
            [self releaseAllButtons];
            [self endPhoneMouseCapture];
            if (NCLRVirtualMouseMode) [NCLRVirtualMouse.shared refresh];
            NCLRLog(@"input: iPhone returned to touch input");
        }
    } else if (buttonChanged || (onlyMouseContacts && physicalButton)) {
        [self beginPhoneMouseCapture];
        [self reconcileButtons];
    }
    if (onlyMouseContacts && !self.loggedSuppressedPhoneTouch) {
        self.loggedSuppressedPhoneTouch = YES;
        NCLRLog(@"input: filtered a UIKit mouse contact from the game touch stream");
    }
    return onlyMouseContacts;
}

- (void)handlePointerEvent:(UIEvent *)event {
    if (!self.mouse || (event.type != UIEventTypeHover && event.type != UIEventTypeTouches)) return;
    if (NCLRUsesPhoneMouseCapture()) {
        // Some iPhone pointing devices expose button edges on a hover event.
        // Use the mask only; its absolute coordinates belong to UIKit.
        if (event.type == UIEventTypeHover && self.phoneMouseCaptured && !self.phoneUIKitButtonContact &&
            self.phoneUIKitButtons != event.buttonMask &&
            ([event touchesForWindow:self.gamePointerWindow].count ||
             (self.touchOverlayWindow && [event touchesForWindow:self.touchOverlayWindow].count))) {
            self.phoneUIKitButtons = event.buttonMask;
            [self reconcileButtons];
        }
        return;
    }
    [self refreshPointerLock];
    UIWindow *window = self.gamePointerWindow;
    if (!self.mouseInputActive || self.lockHeld || self.mouseLook || !window) return;
    UIView *view = window.rootViewController.view;
    if (!view) return;
    NSSet<UITouch *> *touches = [event touchesForWindow:window];
    if (self.touchForwarderWindow == window && !self.touchOverlayWindow.hidden) {
        NSSet<UITouch *> *overlayTouches = [event touchesForWindow:self.touchOverlayWindow];
        if (overlayTouches.count) touches = [touches ?: [NSSet set] setByAddingObjectsFromSet:overlayTouches];
    }
    UITouch *pointer = nil;
    BOOL buttonEdge = NO;
    BOOL contactDown = NO;
    for (UITouch *touch in touches) {
        if (event.type == UIEventTypeHover) {
            if (touch.type != UITouchTypePencil &&
                (touch.phase == UITouchPhaseRegionEntered || touch.phase == UITouchPhaseRegionMoved)) {
                pointer = touch;
            }
            continue;
        }
        if (touch.type != UITouchTypeIndirectPointer) continue;
        switch (touch.phase) {
            case UITouchPhaseBegan:
                buttonEdge = YES;
                contactDown = YES;
                pointer = touch;
                break;
            case UITouchPhaseMoved:
                contactDown = YES;
                pointer = touch;
                break;
            case UITouchPhaseStationary:
                contactDown = YES;
                break;
            case UITouchPhaseEnded:
                buttonEdge = YES;
                if (!pointer) pointer = touch;
                break;
            case UITouchPhaseCancelled:
                buttonEdge = YES;
                break;
            default:
                break;
        }
    }
    if (pointer) {
        UIWindow *source = pointer.window ?: window;
        CGPoint point = [pointer locationInView:source];
        if (source != window) point = [source convertPoint:point toWindow:window];
        self.cursor = [view convertPoint:point fromView:window];
        self.cursorReady = YES;
        [self publishMenuCursorInView:view];
    }
    if (buttonEdge || (pointer && event.type == UIEventTypeHover)) {
        UIEventButtonMask mask = buttonEdge && !contactDown ? 0 : event.buttonMask;
        [self reconcileButton:0 pressed:(mask & UIEventButtonMaskPrimary) != 0 lockout:&_leftLockout];
        [self reconcileButton:1 pressed:(mask & UIEventButtonMaskSecondary) != 0 lockout:&_rightLockout];
        [self reconcileButton:2 pressed:(mask & UIEventButtonMaskForButtonNumber(3)) != 0
                   lockout:&_middleLockout];
    }
}
@end

@implementation NCLRLegacyPhoneInput
// The reference adapter binds devices when the game starts and releases them
// when it stops. Pre-game diagnostics inspect discovery without binding input.
- (void)startMouseObservation {
}

- (NSString *)mouseDiagnostics {
    GCMouse *mouse = self.mouse ?: GCMouse.current ?: GCMouse.mice.firstObject;
    NSString *status = self.mouse.mouseInput.mouseMovedHandler ? @"已绑定" :
        (mouse ? @"已发现，进入游戏后绑定" : @"未发现设备");
    return [NSString stringWithFormat:@"输入路径 iPhone 旧版\nGameController %@ · 辅助触控 %@\n原始回调 · 移动 %lu · 按键 %lu · 滚轮 %lu\n送入游戏 · 移动 %lu",
            status, UIAccessibilityIsAssistiveTouchRunning() ? @"开" : @"关",
            (unsigned long)self.rawMouseMoves, (unsigned long)self.rawMouseButtons,
            (unsigned long)self.rawMouseScrolls, (unsigned long)self.gameMouseMoves];
}

- (void)start {
    if (self.running) return;
    self.running = YES;
    NCLRGamepadSuspended = NO;
    self.gameMouseMoves = 0;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCKeyboardDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCKeyboardDidDisconnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCMouseDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCMouseDidDisconnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCControllerDidConnectNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:GCControllerDidDisconnectNotification object:nil];
    NCLRObserveGamepadCurrent(self);
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(devicesChanged:)
                   name:UIApplicationDidEnterBackgroundNotification object:nil];
    // iPadOS grants and drops the pointer lock on its own (a system gesture, a
    // scene that stops qualifying, Escape): watch the real state instead of
    // assuming the lock follows our preference.
    [center addObserver:self selector:@selector(pointerLockStateChanged:)
                   name:UIPointerLockStateDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(windowBecameKey:)
                   name:UIWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(windowResignedKey:)
                   name:UIWindowDidResignKeyNotification object:nil];
    // UIKit can drop a device's handlers while the app is in the background or
    // while the system keyboard takes over. A slow tick reinstalls them even
    // when no connect notification arrives.
    self.watchdog = [NSTimer timerWithTimeInterval:1.0
                                            target:self
                                          selector:@selector(watchdogTick:)
                                          userInfo:nil
                                           repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.watchdog forMode:NSRunLoopCommonModes];
    // A click can change the pointer path mid-press (granting or dropping the
    // lock), and the system swallows the release with it; GameController gives
    // us no second edge. Poll the buttons so a lost release cannot leave the
    // game attacking forever; real edges still arrive first and are deduped.
    self.buttonWatch = [NSTimer timerWithTimeInterval:0.1
                                               target:self
                                             selector:@selector(buttonWatchTick:)
                                             userInfo:nil
                                              repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.buttonWatch forMode:NSRunLoopCommonModes];
    [self startTouchHaptics];
    [self refreshDevices];
    [NCLRVirtualMouse.shared start];
}

- (void)stop {
    if (!self.running) return;
    self.running = NO;
    [self.watchdog invalidate];
    self.watchdog = nil;
    [self.buttonWatch invalidate];
    self.buttonWatch = nil;
    [self stopTouchHaptics];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self removeTouchBridge];
    [NCLRVirtualMouse.shared stop];
    [self detachKeyboard:YES];
    [self detachMouse];
    NCLRStopGamepad();
    [self refreshPointerLock];
    self.imeActive = NO;
    horizon_ios_set_hardware_input(0, 0);
    self.cursorReady = NO;
}

- (void)devicesChanged:(NSNotification *)note {
    if ([note.name isEqualToString:UIApplicationWillResignActiveNotification] ||
        [note.name isEqualToString:UIApplicationDidEnterBackgroundNotification]) {
        // Leaving the app is another place a release never arrives; the game
        // must not keep mining behind the launcher.
        [self.touchForwarder cancelActiveTouches];
        [self releaseAllButtons];
        for (NSNumber *code in self.keysDown) {
            if (NCLRHardwareGameActive) {
                horizon_ios_hardware_key(code.unsignedShortValue, 0, 0, 0);
            }
        }
        [self.keysDown removeAllObjects];
        NCLRStopGamepad();
    } else if ([note.name isEqualToString:UIApplicationDidBecomeActiveNotification]) {
        NCLRGamepadSuspended = NO;
    }
    __weak typeof(self) weakSelf = self;
    NCLRRunOnMain(^{ [weakSelf refreshDevices]; });
}

- (void)refreshDevices {
    if (!self.running) return;
    NCLRRestoreVisibleKeyWindow();
    [self ensureTouchBridge];
    // Another path to the pad: the device watchdog runs even when the pad's
    // own timer is delayed by a long frame or a screen transition.
    [NCLRVirtualMouse.shared attach];
    [NCLRMenuWheel.shared refresh];
    GCKeyboard *keyboard = GCKeyboard.coalescedKeyboard;
    GCMouse *mouse = GCMouse.current;
    if (!mouse) {
        mouse = GCMouse.mice.firstObject;
    }
    self.keyboardMissTicks = keyboard ? 0 : self.keyboardMissTicks + 1;
    self.mouseMissTicks = mouse ? 0 : self.mouseMissTicks + 1;
    // A Bluetooth device can briefly drop off GameController while it rekeys.
    // Keep the last device and its handlers for a few watchdog ticks so a
    // transient miss does not flap the touch controls or the mouse capture.
    GCKeyboard *wantedKeyboard = keyboard ?: (self.keyboardMissTicks >= 3 ? nil : self.keyboard);
    GCMouse *wantedMouse = mouse ?: (self.mouseMissTicks >= 3 ? nil : self.mouse);
    if (wantedKeyboard != self.keyboard ||
        (wantedKeyboard && wantedKeyboard.keyboardInput.keyChangedHandler == nil)) {
        [self detachKeyboard:YES];
        self.keyboard = wantedKeyboard;
        [self attachKeyboard:wantedKeyboard];
    }
    if (wantedMouse != self.mouse ||
        (wantedMouse && wantedMouse.mouseInput.mouseMovedHandler == nil)) {
        [self detachMouse];
        self.mouse = wantedMouse;
        [self attachMouse:wantedMouse];
    }
    NCLRRefreshGamepad();
    BOOL hasKeyboard = self.keyboard != nil;
    BOOL hasMouse = self.mouse != nil;
    horizon_ios_set_hardware_input((hasKeyboard || hasMouse) ? 1 : 0, hasMouse ? 1 : 0);
    // With no GCMouse, AssistiveTouch or an iPad trackpad is the pointer: its
    // UIKit contacts become the mouse. With one attached, GameController sends it.
    horizon_ios_set_indirect_pointer_as_mouse(hasMouse ? 0 : 1);
    [self refreshPointerLock];
    [self reconcileButtons];
}

- (void)setTouchOverlayEnabled:(BOOL)enabled {
    if (!enabled) {
        [self.touchForwarder cancelActiveTouches];
        if (self.touchForwarder.mouseContact) {
            [self releaseAllButtons];
            self.touchForwarder.mouseContact = nil;
        }
    }
    self.touchOverlayWindow.hidden = !enabled || self.touchForwarder == nil;
}

- (void)ensureTouchBridgeOnWindow:(UIWindow *)window {
    if (!NCLRHardwareGameActive || !NCLRNeedsTouchBridge()) return;
    if (!window || window.hidden || window.alpha < 0.01) {
        static BOOL logged;
        if (!logged && self.running) {
            logged = YES;
            NCLRLog(@"touch bridge: no visible window yet");
        }
        return;
    }
    if ([window.rootViewController isKindOfClass:UIAlertController.class]) return;
    // The launcher has its own UIWindow; only winit's game window
    // (WinitUIWindow) needs the bridge. Installing it on the launcher window
    // made "start game" and every toggle/button dead, because the recognizer
    // cancelled the launcher's taps.
    if (![NSStringFromClass(window.class) containsString:@"Winit"]) return;
    UIView *game = window.rootViewController.view;
    UIWindowScene *scene = window.windowScene;
    if (!game || !scene) return;
    BOOL legacyTouch = NCLRLegacyTouchDispatch();
    if (self.touchForwarderWindow == window && self.touchForwarder.gameView == game) {
        if (legacyTouch) self.touchOverlayWindow.frame = [window convertRect:window.bounds toCoordinateSpace:scene.coordinateSpace];
        return;
    }

    // Some iOS versions never deliver fingers to the winit window. Receive
    // them in a plain UIKit window and convert to the game view's coordinates.
    [self removeTouchBridge];
    UIWindow *overlay = [[NCLRTouchOverlayWindow alloc] initWithWindowScene:scene];
    if (legacyTouch) overlay.frame = [window convertRect:window.bounds toCoordinateSpace:scene.coordinateSpace];
    overlay.windowLevel = UIWindowLevelNormal + 1;
    overlay.backgroundColor = UIColor.clearColor;
    UIViewController *root = [NCLRTouchOverlayController new];
    NCLRTouchForwarder *forwarder = [[NCLRTouchForwarder alloc] initWithFrame:window.bounds];
    forwarder.gameView = game;
    forwarder.sharedMouseContacts = self.phoneMouseContacts;
    root.view = forwarder;
    overlay.rootViewController = root;
    self.touchOverlayWindow = overlay;
    self.touchForwarder = forwarder;
    self.touchForwarderWindow = window;
    window.userInteractionEnabled = YES;
    game.userInteractionEnabled = YES;
    game.multipleTouchEnabled = YES;
    [self setTouchOverlayEnabled:YES];
    if (!window.isKeyWindow) [window makeKeyWindow];
    NCLRLog(@"touch diag: bridge installed gameFrame=%@ overlayFrame=%@ hidden=%d key=%d",
            NSStringFromCGRect(window.frame), NSStringFromCGRect(overlay.frame), overlay.hidden, window.isKeyWindow);
    if (!self.touchBridgeLogged) {
        self.touchBridgeLogged = YES;
        NCLRLog(@"touch bridge: iOS %ld target=%@(overlay) viewClass=%@ key=%d",
                (long)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                NSStringFromClass(overlay.class),
                NSStringFromClass(game.class), window.isKeyWindow);
    }
}

- (void)refreshPointerLock {
    UIWindow *window = [self keyWindowForPointer];
    UIWindowScene *scene = window.windowScene;
    BOOL focused = self.running && NCLRHardwareGameActive && window.isKeyWindow &&
        [NSStringFromClass(window.class) containsString:@"Winit"] &&
        scene.activationState == UISceneActivationStateForegroundActive &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        !window.rootViewController.presentedViewController;
    UIWindow *gameWindow = focused ? window : nil;
    BOOL active = focused && self.mouse != nil && !self.imeActive;
    BOOL mouseLook = active && horizon_ios_pointer_hidden() != 0;
    BOOL desired = active && (NCLRMouseCursorStyleValue != NCLRMouseCursorSystem || mouseLook);
    BOOL held = active && scene.pointerLockState.isLocked;
    BOOL windowChanged = gameWindow != self.gamePointerWindow;
    BOOL requestChanged = windowChanged || desired != self.lockDesired;
    BOOL gameCursor = focused && !self.imeActive &&
        (NCLRVirtualMouseMode || held || (active && self.legacyMenuUsesRelativeMotion));
    BOOL cursorChanged = gameCursor != self.virtualCursorVisible;
    self.virtualCursorVisible = gameCursor;
    if (!requestChanged && held == self.lockHeld && mouseLook == self.mouseLook
        && active == self.mouseInputActive && !cursorChanged) return;

    self.gamePointerWindow = gameWindow;
    self.lockDesired = desired;
    self.lockHeld = held;
    self.mouseLook = mouseLook;
    self.mouseInputActive = active;
    if (windowChanged) {
        self.cursorReady = NO;
        self.legacyMenuUsesRelativeMotion = NO;
        self.legacyMenuReceivedHover = NO;
    }
    [self releaseAllButtons];
    if (held && !mouseLook) {
        [self publishMenuCursorInView:gameWindow.rootViewController.view];
    }
    horizon_ios_set_locked_mouse_cursor(gameCursor ? 1 : 0);
    if (requestChanged) [self requestPointerLock];
    NCLRLog(@"pointer: request=%d locked=%d look=%d", desired, held, mouseLook);
}

- (BOOL)usesHardwareButtons {
    return self.mouseInputActive && (self.lockHeld || self.mouseLook || self.legacyMenuUsesRelativeMotion);
}

- (void)reconcileButtons {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    GCMouse *mouse = self.mouse;
    if (!mouse) {
        [self setButton:0 down:NO];
        [self setButton:1 down:NO];
        [self setButton:2 down:NO];
        self.leftLockout = NO;
        self.rightLockout = NO;
        self.middleLockout = NO;
        return;
    }
    if (![self usesHardwareButtons]) {
        if (!mouse.mouseInput.leftButton.isPressed) self.leftLockout = NO;
        if (!mouse.mouseInput.rightButton.isPressed) self.rightLockout = NO;
        if (!mouse.mouseInput.middleButton.isPressed) self.middleLockout = NO;
        return;
    }
    [self reconcileButton:0 pressed:mouse.mouseInput.leftButton.isPressed || (self.directMouseButtons & UIEventButtonMaskPrimary)
                  lockout:&_leftLockout];
    [self reconcileButton:1 pressed:mouse.mouseInput.rightButton.isPressed || (self.directMouseButtons & UIEventButtonMaskSecondary)
                  lockout:&_rightLockout];
    [self reconcileButton:2 pressed:mouse.mouseInput.middleButton.isPressed || (self.directMouseButtons & UIEventButtonMaskForButtonNumber(3))
                  lockout:&_middleLockout];
}

- (void)releaseAllButtons {
    self.directMouseButtons = 0;
    GCMouse *mouse = self.mouse;
    if (mouse) {
        self.leftLockout = mouse.mouseInput.leftButton.isPressed;
        self.rightLockout = mouse.mouseInput.rightButton.isPressed;
        self.middleLockout = mouse.mouseInput.middleButton.isPressed;
    }
    [self setButton:0 down:NO];
    [self setButton:1 down:NO];
    [self setButton:2 down:NO];
}

- (void)setButton:(int)button down:(BOOL)down {
    if (down && UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    BOOL *slot = NULL;
    switch (button) {
        case 0: slot = &_leftDown; break;
        case 1: slot = &_rightDown; break;
        case 2: slot = &_middleDown; break;
        default: return;
    }
    if (*slot == down) return;
    *slot = down;
    // Horizon PE: a real mouse is the pointer, so the touch-driven one never
    // sends a second click beside it.
    if (NCLRHardwareGameActive && GCMouse.mice.count == 0) {
        horizon_ios_hardware_mouse_button(button, down ? 1 : 0);
    }
    if (!down && self.lockDesired && !self.lockHeld) {
        // A click is the user gesture iPadOS wants before it grants back a lock
        // it dropped, and the field rule is to ask on the release: asking on
        // the press flips the pointer path in the middle of the click and
        // strands its release on the other one.
        [self requestPointerLock];
    }
}

- (void)attachMouse:(GCMouse *)mouse {
    if (!mouse) return;
    mouse.handlerQueue = dispatch_get_main_queue();
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *input, float deltaX, float deltaY) {
        (void)input;
        // GameController calls this on the main queue at the mouse's report
        // rate. Passing each report straight on lets the game's own accumulator
        // feed one turn per frame; batching here added a queue hop and made the
        // view move in steps.
        NCLRHardwareInput.shared.rawMouseMoves++;
        [NCLRHardwareInput.shared applyMotionDX:deltaX dy:deltaY];
    };
    mouse.mouseInput.leftButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRRunOnMain(^{
            NCLRLegacyPhoneInput *input = (NCLRLegacyPhoneInput *)NCLRHardwareInput.shared;
            input.rawMouseButtons++;
            [input refreshPointerLock];
            if ([input usesHardwareButtons]) {
                [input reconcileButton:0 pressed:pressed || (input.directMouseButtons & UIEventButtonMaskPrimary)
                                 lockout:&input->_leftLockout];
            } else if (!pressed) {
                input.leftLockout = NO;
            }
        });
    };
    mouse.mouseInput.rightButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRRunOnMain(^{
            NCLRLegacyPhoneInput *input = (NCLRLegacyPhoneInput *)NCLRHardwareInput.shared;
            input.rawMouseButtons++;
            [input refreshPointerLock];
            if ([input usesHardwareButtons]) {
                [input reconcileButton:1 pressed:pressed || (input.directMouseButtons & UIEventButtonMaskSecondary)
                                 lockout:&input->_rightLockout];
            } else if (!pressed) {
                input.rightLockout = NO;
            }
        });
    };
    mouse.mouseInput.middleButton.pressedChangedHandler =
        ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        (void)button; (void)value;
        NCLRRunOnMain(^{
            NCLRLegacyPhoneInput *input = (NCLRLegacyPhoneInput *)NCLRHardwareInput.shared;
            input.rawMouseButtons++;
            [input refreshPointerLock];
            if ([input usesHardwareButtons]) {
                [input reconcileButton:2 pressed:pressed || (input.directMouseButtons & UIEventButtonMaskForButtonNumber(3))
                                 lockout:&input->_middleLockout];
            } else if (!pressed) {
                input.middleLockout = NO;
            }
        });
    };
    // The scroll wheel arrives as raw axes: vertical motion rides the first
    // axis with the sign flipped, horizontal motion the second. The game reads
    // a positive delta as a scroll up, so negate the vertical axis here.
    mouse.mouseInput.scroll.valueChangedHandler =
        ^(GCControllerDirectionPad *pad, float xValue, float yValue) {
        (void)pad;
        float horizontal = yValue;
        float vertical = -xValue;
        if (horizontal == 0.0f && vertical == 0.0f) return;
        NCLRRunOnMain(^{
            NCLRLegacyPhoneInput *input = (NCLRLegacyPhoneInput *)NCLRHardwareInput.shared;
            input.rawMouseScrolls++;
            if (input.mouseInputActive && input.gamePointerWindow.isKeyWindow) {
                horizon_ios_hardware_mouse_scroll(horizontal, vertical);
            }
        });
    };
    self.cursorReady = NO;
    [self reconcileButtons];
}

- (void)detachMouse {
    GCMouse *mouse = self.mouse;
    if (mouse) {
        mouse.mouseInput.mouseMovedHandler = nil;
        mouse.mouseInput.leftButton.pressedChangedHandler = nil;
        mouse.mouseInput.rightButton.pressedChangedHandler = nil;
        mouse.mouseInput.middleButton.pressedChangedHandler = nil;
        mouse.mouseInput.scroll.valueChangedHandler = nil;
    }
    self.mouse = nil;
    for (int button = 0; button < 3; button++) {
        [self setButton:button down:NO];
    }
    self.leftLockout = NO;
    self.rightLockout = NO;
    self.middleLockout = NO;
    self.cursorReady = NO;
    self.legacyMenuReceivedHover = NO;
    self.legacyMenuUsesRelativeMotion = NO;
}

- (void)applyMotionDX:(float)deltaX dy:(float)deltaY {
    if (!self.mouse || !isfinite(deltaX) || !isfinite(deltaY) ||
        (deltaX == 0 && deltaY == 0)) return;
    if ((horizon_ios_pointer_hidden() != 0) != self.mouseLook && !self.imeActive) {
        [self refreshPointerLock];
    }
    if (!self.mouseInputActive || !self.gamePointerWindow.isKeyWindow) return;
    if (self.mouseLook) {
        self.gameMouseMoves++;
        double dx = NCLRMouseSwapAxes ? deltaY : deltaX;
        double dy = -(NCLRMouseSwapAxes ? deltaX : deltaY);
        if (NCLRMouseInvertX) dx = -dx;
        if (NCLRMouseInvertY) dy = -dy;
        horizon_ios_hardware_mouse_delta(dx * NCLRMouseSensitivity, dy * NCLRMouseSensitivity);
    } else if (self.lockHeld || (NCLRCurrentInputRoute() == NCLRInputRouteLegacyPhone && !self.legacyMenuReceivedHover)) {
        if (!self.lockHeld && !self.legacyMenuUsesRelativeMotion) {
            self.legacyMenuUsesRelativeMotion = YES;
            horizon_ios_set_locked_mouse_cursor(1);
            NCLRLog(@"input: using iPhone relative menu cursor until UIKit hover arrives");
        }
        self.gameMouseMoves++;
        UIView *view = self.gamePointerWindow.rootViewController.view;
        if (!self.cursorReady) [self publishMenuCursorInView:view];
        self.cursor = CGPointMake(self.cursor.x + deltaX, self.cursor.y - deltaY);
        [self publishMenuCursorInView:view];
    }
}

- (void)handlePointerEvent:(UIEvent *)event {
    if (!self.mouse || (event.type != UIEventTypeHover && event.type != UIEventTypeTouches)) return;
    [self refreshPointerLock];
    UIWindow *window = self.gamePointerWindow;
    if (!self.mouseInputActive || self.lockHeld || self.mouseLook || !window) return;
    if (self.legacyMenuUsesRelativeMotion &&
        (event.type != UIEventTypeHover || self.leftDown || self.rightDown || self.middleDown)) return;
    UIView *view = window.rootViewController.view;
    if (!view) return;
    NSSet<UITouch *> *touches = [event touchesForWindow:window];
    if (self.touchForwarderWindow == window && !self.touchOverlayWindow.hidden) {
        NSSet<UITouch *> *overlayTouches = [event touchesForWindow:self.touchOverlayWindow];
        if (overlayTouches.count) touches = [touches ?: [NSSet set] setByAddingObjectsFromSet:overlayTouches];
    }
    UITouch *pointer = nil;
    BOOL buttonEdge = NO;
    BOOL contactDown = NO;
    for (UITouch *touch in touches) {
        if (event.type == UIEventTypeHover) {
            if (touch.type != UITouchTypePencil &&
                (touch.phase == UITouchPhaseRegionEntered || touch.phase == UITouchPhaseRegionMoved)) {
                pointer = touch;
            }
            continue;
        }
        if (touch.type != UITouchTypeIndirectPointer) continue;
        switch (touch.phase) {
            case UITouchPhaseBegan:
                buttonEdge = YES;
                contactDown = YES;
                pointer = touch;
                break;
            case UITouchPhaseMoved:
                contactDown = YES;
                pointer = touch;
                break;
            case UITouchPhaseStationary:
                contactDown = YES;
                break;
            case UITouchPhaseEnded:
                buttonEdge = YES;
                if (!pointer) pointer = touch;
                break;
            case UITouchPhaseCancelled:
                buttonEdge = YES;
                break;
            default:
                break;
        }
    }
    if (pointer) {
        if (event.type == UIEventTypeHover && NCLRCurrentInputRoute() == NCLRInputRouteLegacyPhone) {
            self.legacyMenuReceivedHover = YES;
            if (self.legacyMenuUsesRelativeMotion) {
                self.legacyMenuUsesRelativeMotion = NO;
                horizon_ios_set_locked_mouse_cursor(0);
            }
        }
        UIWindow *source = pointer.window ?: window;
        CGPoint point = [pointer locationInView:source];
        if (source != window) point = [source convertPoint:point toWindow:window];
        self.cursor = [view convertPoint:point fromView:window];
        self.cursorReady = YES;
        [self publishMenuCursorInView:view];
    }
    if (!self.touchForwarder.mouseContact && (buttonEdge || (pointer && event.type == UIEventTypeHover))) {
        UIEventButtonMask mask = buttonEdge && !contactDown ? 0 : event.buttonMask;
        [self reconcileButton:0 pressed:(mask & UIEventButtonMaskPrimary) != 0 lockout:&_leftLockout];
        [self reconcileButton:1 pressed:(mask & UIEventButtonMaskSecondary) != 0 lockout:&_rightLockout];
        [self reconcileButton:2 pressed:(mask & UIEventButtonMaskForButtonNumber(3)) != 0
                   lockout:&_middleLockout];
    }
}
@end

static NSString *NCLRModSwitchesPath(void) {
    return [NCLRDocuments() stringByAppendingPathComponent:@"horizon-mods.txt"];
}

#pragma mark - WASM memory

static NSString *const kNCLRWasmMemoryMibKey = @"NCLRWasmMemoryMib";
static NSInteger const kNCLRWasmMemoryDefaultMib = 1024;
static NSInteger const kNCLRWasmMemoryStepMib = 256;
static NSInteger const kNCLRWasmMemoryMinimumMib = 256;
static NSInteger const kNCLRWasmMemoryMaximumMib = 4096;

/// The wasm memory limit this device runs with, in MiB. The engine reserves a group's linear
/// memory up to this limit, so a lower value leaves the iOS process more address space.
static NSInteger NCLRWasmMemoryMib(void) {
    NSInteger value = [[NSUserDefaults standardUserDefaults] integerForKey:kNCLRWasmMemoryMibKey];
    if (value < kNCLRWasmMemoryMinimumMib || value > kNCLRWasmMemoryMaximumMib) {
        return kNCLRWasmMemoryDefaultMib;
    }
    return value / kNCLRWasmMemoryStepMib * kNCLRWasmMemoryStepMib;
}

/// Writes `wasm.memory_cap_mib` into horizon-mods.txt, the engine's own mod list. The line is
/// kept beside the mod switches and key bindings the launcher and the game store there.
static void NCLRWriteWasmMemoryCap(NSInteger mib) {
    NSString *path = NCLRModSwitchesPath();
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length == 0 || [line hasPrefix:@"wasm.memory_cap_mib:"]) continue;
        [lines addObject:line];
    }
    [lines addObject:[NSString stringWithFormat:@"wasm.memory_cap_mib:%ld", (long)mib]];
    [[lines componentsJoinedByString:@"\n"] writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:nil];
}

static NSDictionary<NSString *, NSNumber *> *NCLRReadModSwitches(void) {
    NSString *text = [NSString stringWithContentsOfFile:NCLRModSwitchesPath()
                                               encoding:NSUTF8StringEncoding error:nil];
    NSMutableDictionary *switches = [NSMutableDictionary dictionary];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@"mod."]) continue;
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *key = [line substringWithRange:NSMakeRange(3, colon.location - 3)];
        NSString *value = [[line substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        switches[key] = @([value isEqualToString:@"true"]);
    }
    return switches;
}

static void NCLRWriteModSwitch(NSString *identifier, BOOL enabled, BOOL remove) {
    if (identifier.length == 0) return;
    NSString *path = NCLRModSwitchesPath();
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSString *prefix = [NSString stringWithFormat:@"mod.%@:", identifier];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length == 0 || [line hasPrefix:prefix]) continue;
        [lines addObject:line];
    }
    if (!remove) [lines addObject:[NSString stringWithFormat:@"mod.%@:%@", identifier, enabled ? @"true" : @"false"]];
    [[lines componentsJoinedByString:@"\n"] writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:nil];
}

@implementation NCLRVirtualMouse

+ (instancetype)shared {
    static NCLRVirtualMouse *mouse;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mouse = [[NCLRVirtualMouse alloc] init]; });
    return mouse;
}

- (void)start { [self refresh]; }

- (void)stop {
    horizon_ios_set_virtual_mouse_mode(0);
    horizon_ios_set_virtual_mouse(0);
}

- (void)attach {
    BOOL enabled = NCLRVirtualMouseMode && NCLRHardwareGameActive &&
        NCLRHardwareInput.shared.running &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    horizon_ios_set_virtual_mouse_mode(enabled ? 1 : 0);
    horizon_ios_set_virtual_mouse_speed(NCLRMouseSensitivity);
}

- (void)refresh {
    [self attach];
    [NCLRMenuWheel.shared refresh];
    [NCLRHardwareInput.shared refreshPointerLock];
}
@end

/// Horizon PE's two-finger scroll, for the screens that take touches.
@implementation NCLRMenuWheel

+ (instancetype)shared {
    static NCLRMenuWheel *wheel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ wheel = [[NCLRMenuWheel alloc] init]; });
    return wheel;
}

- (UIWindow *)hostWindow {
    UIWindow *overlay = NCLRHardwareInput.shared.touchOverlayWindow;
    if (overlay && !overlay.hidden) return overlay;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01) continue;
            if (![NSStringFromClass(window.class) containsString:@"Winit"]) continue;
            return window;
        }
    }
    return nil;
}

- (void)refresh {
    if (NCLRVirtualMouseMode ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        // The engine virtual pointer owns these contacts.
        [self detach];
        return;
    }
    UIWindow *window = [self hostWindow];
    if (!window) {
        [self detach];
        return;
    }
    if (self.pan && self.host == window) return;
    [self detach];
    self.pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    self.pan.minimumNumberOfTouches = 2;
    self.pan.maximumNumberOfTouches = 2;
    self.pan.cancelsTouchesInView = NO;
    self.pan.delaysTouchesBegan = NO;
    self.pan.delaysTouchesEnded = NO;
    self.pan.allowedTouchTypes = @[@(UITouchTypeDirect)];
    self.pan.delegate = self;
    [window addGestureRecognizer:self.pan];
    self.host = window;
}

- (void)detach {
    if (self.pan) {
        [self.pan.view removeGestureRecognizer:self.pan];
        self.pan = nil;
    }
    self.host = nil;
    self.x = 0.0;
    self.y = 0.0;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    if (NCLRVirtualMouseMode) return NO;
    for (UIView *view = touch.view; view; view = view.superview) {
        if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UITextView.class]) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)gestureRecognizer;
    (void)other;
    return YES;
}

- (void)panned:(UIPanGestureRecognizer *)pan {
    // Only a screen that owns the fingers scrolls: in the world two fingers
    // are the game's own touch controls.
    if (NCLRVirtualMouseMode || !horizon_ios_menu_open()) return;
    UIView *view = pan.view;
    if (!view) return;
    CGPoint translation = [pan translationInView:view];
    [pan setTranslation:CGPointZero inView:view];
    self.x += translation.x;
    self.y += translation.y;
    CGFloat linesX = 0.0;
    CGFloat linesY = 0.0;
    while (self.x >= 18.0) { self.x -= 18.0; linesX += 1.0; }
    while (self.x <= -18.0) { self.x += 18.0; linesX -= 1.0; }
    while (self.y >= 18.0) { self.y -= 18.0; linesY += 1.0; }
    while (self.y <= -18.0) { self.y += 18.0; linesY -= 1.0; }
    if (linesX != 0.0 || linesY != 0.0) {
        // Fingers down scroll down, as a trackpad does.
        horizon_ios_hardware_mouse_scroll(linesX, -linesY);
    }
    if (pan.state == UIGestureRecognizerStateEnded ||
        pan.state == UIGestureRecognizerStateCancelled ||
        pan.state == UIGestureRecognizerStateFailed) {
        self.x = 0.0;
        self.y = 0.0;
    }
}
@end
#pragma mark - Keymap

static NSString *const NCLRTouchControllerPreference = @"NCLRTouchController";
static NSString *const NCLRHardwareInputPreference = @"NCLRHardwareInputPreferences";

static NSString *NCLRKeypadPath(void) {
    return [NCLRDocuments() stringByAppendingPathComponent:@"keymap.json"];
}

static NSDictionary *NCLRKeypadConfiguration(NSData *data) {
    if (data.length == 0) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![parsed isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *json = parsed;
    if (json[@"version"] && json[@"layouts"]) return nil;
    if (![json[@"layout"] isKindOfClass:NSDictionary.class] &&
        ![json[@"bindings"] isKindOfClass:NSDictionary.class] &&
        ![json[@"touchMode"] isKindOfClass:NSString.class] &&
        ![json[@"buttonSize"] isKindOfClass:NSNumber.class]) return nil;
    return json;
}

static NSDictionary *NCLRReadKeypadConfiguration(void) {
    return NCLRKeypadConfiguration([NSData dataWithContentsOfFile:NCLRKeypadPath()]);
}

static NSMutableDictionary *NCLRReadRawKeymap(void) {
    NSData *data = [NSData dataWithContentsOfFile:NCLRKeypadPath()];
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    return [parsed isKindOfClass:NSMutableDictionary.class] ? parsed : [NSMutableDictionary dictionary];
}

/// The in-game panel's settings live in the same keymap.json the launcher
/// edits, so both sides see one value.
static CGFloat NCLRKeymapNumber(NSString *key, CGFloat fallback) {
    NSNumber *value = NCLRReadRawKeymap()[key];
    return [value isKindOfClass:NSNumber.class] && isfinite(value.doubleValue) ? value.doubleValue : fallback;
}

static void NCLRKeymapSetValue(NSString *key, id value) {
    NSMutableDictionary *json = NCLRReadRawKeymap();
    [json removeObjectForKey:@"invertY"];
    [json removeObjectForKey:@"useOnce"];
    json[key] = value;
    NSData *data = [NSJSONSerialization dataWithJSONObject:json
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    [data writeToFile:NCLRKeypadPath() atomically:YES];
}

static BOOL NCLRInputFlag(NSDictionary *json, NSString *key) {
    NSNumber *value = json[key];
    return [value isKindOfClass:NSNumber.class] && value.boolValue;
}

static CGFloat NCLRInputSensitivity(NSDictionary *json, NSString *key, CGFloat fallback,
                                    CGFloat minimum, CGFloat maximum) {
    NSNumber *value = json[key];
    if (![value isKindOfClass:NSNumber.class] || !isfinite(value.doubleValue)) return fallback;
    return MAX(minimum, MIN(maximum, value.doubleValue));
}

static NSString *NCLRTouchpadPath(void) {
    return [NCLRDocuments() stringByAppendingPathComponent:@"touchpad.json"];
}

static NCLRTouchpadProfile *NCLRReadTouchpadProfile(void) {
    NCLRTouchpadProfile *profile = [[NCLRTouchpadProfile alloc] initWithDocumentsDirectory:NCLRDocuments()];
    if (![NSFileManager.defaultManager fileExistsAtPath:NCLRTouchpadPath()]) {
        NSDictionary *legacy = NCLRReadKeypadConfiguration();
        if (NCLRInputFlag(legacy, @"experimentalPixelTouch")) {
            profile.movement = [legacy[@"bedrockMovement"] isEqual:@"joystick"] ? @"joystick" : @"dpad";
            profile.interaction = [legacy[@"bedrockInteraction"] isEqual:@"crosshair"] ? @"crosshair" : @"touch";
        }
    }
    return profile;
}

static NSString *NCLRActiveTouchController(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *selected = [defaults stringForKey:NCLRTouchControllerPreference];
    if ([selected isEqualToString:@"touchpad"] || [selected isEqualToString:@"keypad"]) return selected;

    NSDictionary *legacy = NCLRReadKeypadConfiguration();
    BOOL experimental = NCLRInputFlag(legacy, @"experimentalPixelTouch");
    selected = legacy && !experimental ? @"keypad" : @"touchpad";
    if (experimental && ![NSFileManager.defaultManager fileExistsAtPath:NCLRTouchpadPath()]) {
        NSError *error = nil;
        NCLRTouchpadProfile *profile = NCLRReadTouchpadProfile();
        if (![profile saveWithError:&error]) {
            NSLog(@"Unable to migrate touch controls: %@", error);
            return selected;
        }
    }
    [defaults setObject:selected forKey:NCLRTouchControllerPreference];
    return selected;
}

/// The Windows arrow, drawn once into Documents: the fallback for a package
/// that still ships the 5x5 dot as NCLRMenuCursor.png.
static NSURL *NCLRArrowCursorURL(void) {
    static NSURL *url;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NCLRDocuments() stringByAppendingPathComponent:@"menu-cursor-arrow.png"];
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
            UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
            format.scale = 1.0;
            format.opaque = NO;
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64.0, 64.0) format:format];
            NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
                CGContextRef c = context.CGContext;
                CGContextSetLineJoin(c, kCGLineJoinRound);
                CGContextSetLineWidth(c, 3.0);
                CGContextBeginPath(c);
                CGContextMoveToPoint(c, 5.0, 3.0);
                CGContextAddLineToPoint(c, 5.0, 48.0);
                CGContextAddLineToPoint(c, 16.0, 37.0);
                CGContextAddLineToPoint(c, 23.0, 56.0);
                CGContextAddLineToPoint(c, 32.0, 52.5);
                CGContextAddLineToPoint(c, 25.0, 33.5);
                CGContextAddLineToPoint(c, 39.0, 33.5);
                CGContextClosePath(c);
                CGContextSetFillColorWithColor(c, UIColor.whiteColor.CGColor);
                CGContextSetStrokeColorWithColor(c, UIColor.blackColor.CGColor);
                CGContextDrawPath(c, kCGPathFillStroke);
            }];
            [png writeToFile:path atomically:YES];
        }
        url = [NSURL fileURLWithPath:path];
    });
    return url;
}

/// Whether a packaged cursor image is the small dot the old build shipped (5x5),
/// rather than a real pointer: anything this small cannot be an arrow.
static BOOL NCLRCursorImageIsDot(NSURL *url) {
    if (!url) return YES;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return YES;
    NSDictionary *properties =
        CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    NSUInteger width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    return width == 0 || height == 0 || (width <= 8 && height <= 8);
}

static NSURL *NCLRCustomMouseCursorURL(void) {
    return [NSURL fileURLWithPath:[NCLRDocuments() stringByAppendingPathComponent:@"mouse-cursor.png"]];
}

static NSData *NCLRReadMouseCursorPNG(NSURL *url) {
    NSNumber *size = nil;
    if (![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil]
        || size.unsignedLongLongValue == 0 || size.unsignedLongLongValue > 2 * 1024 * 1024) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (!data.length || data.length > 2 * 1024 * 1024) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    BOOL valid = NO;
    if (CFEqual(CGImageSourceGetType(source) ?: CFSTR(""), (__bridge CFStringRef)UTTypePNG.identifier)) {
        NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        NSUInteger width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        NSUInteger height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        if (width > 0 && height > 0 && width <= 256 && height <= 256) {
            CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
            valid = image && CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete;
            if (image) CGImageRelease(image);
        }
    }
    CFRelease(source);
    return valid ? data : nil;
}

@interface NCLRInputPreferences : NSObject
@property (nonatomic, assign) BOOL gyroEnabled;
@property (nonatomic, assign) CGFloat gyroSensitivity;
@property (nonatomic, assign) BOOL gyroInvertX;
@property (nonatomic, assign) BOOL gyroInvertY;
@property (nonatomic, assign) BOOL mouseInvertX;
@property (nonatomic, assign) BOOL mouseInvertY;
@property (nonatomic, assign) BOOL mouseSwapAxes;
@property (nonatomic, assign) CGFloat mouseSensitivity;
@property (nonatomic, assign) NCLRMouseCursorStyle mouseCursorStyle;
@property (nonatomic, assign) BOOL virtualMouse;
+ (instancetype)shared;
- (void)save;
@end

@implementation NCLRInputPreferences
+ (instancetype)shared {
    static NCLRInputPreferences *preferences;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        preferences = [[NCLRInputPreferences alloc] init];
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:NCLRHardwareInputPreference];
        NSDictionary *json = stored ?: NCLRReadKeypadConfiguration();
        preferences.gyroEnabled = NCLRInputFlag(json, @"gyroEnabled");
        preferences.gyroInvertX = NCLRInputFlag(json, @"gyroInvertX");
        preferences.gyroInvertY = NCLRInputFlag(json, @"gyroInvertY");
        preferences.gyroSensitivity = NCLRInputSensitivity(json, @"gyroSensitivity", 1.0, 0.25, 2.5);
        preferences.mouseInvertX = NCLRInputFlag(json, @"mouseInvertX");
        preferences.mouseInvertY = NCLRInputFlag(json, @"mouseInvertY");
        preferences.mouseSwapAxes = NCLRInputFlag(json, @"mouseSwapAxes");
        preferences.mouseSensitivity = NCLRInputSensitivity(json, @"mouseSensitivity", 1.5, 0.5, 10.0);
        preferences.mouseCursorStyle = NCLRUsesPhoneMouseCapture() ? NCLRMouseCursorDot : NCLRMouseCursorSystem;
        NSNumber *cursorStyle = stored[@"mouseCursorStyle"];
        if ([cursorStyle isKindOfClass:NSNumber.class]
            && cursorStyle.integerValue >= NCLRMouseCursorDot
            && cursorStyle.integerValue <= NCLRMouseCursorCustom) {
            preferences.mouseCursorStyle = cursorStyle.integerValue;
        }
        preferences.virtualMouse = NCLRInputFlag(json, @"virtualMouse") ||
            NCLRFlagFile(@"virtual-mouse.txt");
        [preferences updateMouseMirrors];
        if (!stored) [preferences save];
    });
    return preferences;
}

- (void)updateMouseMirrors {
    NCLRMouseInvertX = self.mouseInvertX;
    NCLRMouseInvertY = self.mouseInvertY;
    NCLRMouseSwapAxes = self.mouseSwapAxes;
    NCLRMouseSensitivity = self.mouseSensitivity;
    NCLRMouseCursorStyleValue = self.mouseCursorStyle;
    NCLRVirtualMouseMode = self.virtualMouse;
}

- (void)save {
    [self updateMouseMirrors];
    [NSUserDefaults.standardUserDefaults setObject:@{
        @"gyroEnabled": @(self.gyroEnabled),
        @"gyroSensitivity": @(self.gyroSensitivity),
        @"gyroInvertX": @(self.gyroInvertX),
        @"gyroInvertY": @(self.gyroInvertY),
        @"mouseInvertX": @(self.mouseInvertX),
        @"mouseInvertY": @(self.mouseInvertY),
        @"mouseSwapAxes": @(self.mouseSwapAxes),
        @"mouseSensitivity": @(self.mouseSensitivity),
        @"mouseCursorStyle": @(self.mouseCursorStyle),
        @"virtualMouse": @(self.virtualMouse),
    } forKey:NCLRHardwareInputPreference];
}
@end

static NSString *const NCLRInventoryEscape = @"inventoryEscape";
static NSString *const NCLRPauseEscape = @"pauseEscape";
static NSString *const NCLRInventoryKeyboard = @"inventoryKeyboard";
static NSString *const NCLRPauseKeyboard = @"pauseKeyboard";

static BOOL NCLRIsMenuKey(NSString *key) {
    return [key isEqualToString:NCLRInventoryEscape] || [key isEqualToString:NCLRPauseEscape] ||
        [key isEqualToString:NCLRInventoryKeyboard] || [key isEqualToString:NCLRPauseKeyboard];
}

static CGFloat NCLRKeyWidthForPosition(NSDictionary *position, NSString *key) {
    CGFloat height = [position[@"size"] doubleValue];
    CGFloat width = [position[@"width"] doubleValue];
    if (!isfinite(width) || width <= 0.0) {
        width = NCLRIsMenuKey(key) ? height * 2.2 : height;
    }
    return MAX(0.045, MIN(1.0, width));
}

@interface NCLRKeymap : NSObject
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *bindings;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *positions;
@property (nonatomic, strong) NSMutableSet<NSString *> *deletedKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *triggerModes;
@property (nonatomic, strong) NSMutableSet<NSString *> *swipeThroughKeys;
@property (nonatomic, assign) CGFloat buttonSize;
@property (nonatomic, assign) CGFloat opacity;
@property (nonatomic, copy) NSString *touchMode;
@property (nonatomic, assign) BOOL splitControls;
@property (nonatomic, assign) BOOL dynamicJoystick;
@property (nonatomic, assign) NSInteger layoutVersion;
@property (nonatomic, assign) BOOL leftHanded;
@property (nonatomic, assign) BOOL joystickSprint;
@property (nonatomic, assign) CGFloat sensitivity;
@property (nonatomic, assign) CGFloat joystickDeadzone;
@property (nonatomic, assign) BOOL sprintButton;
@property (nonatomic, assign) NSInteger buttonStyle;
@property (nonatomic, assign) BOOL iconLabels;
/// Images the player gave keypad buttons (`art` in keymap.json): key id ->
/// a file name in `Documents/touchpad-backgrounds/`.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *art;
/// Keypad buttons that press a combination (`combinations` in keymap.json):
/// key id -> the key names, in the order they go down.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *combinations;
/// The player's own captions for keypad buttons, by key id (`labels` in
/// keymap.json): a button reads what they typed instead of the key name.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *labels;
/// The menu pointer's L and R per controller ("touchpad"/"keypad"), as
/// `{"touchpad": {"l": [x, y], "r": [x, y]}, ...}` of screen fractions.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *menuButtons;
@property (nonatomic, strong) NSMutableSet<NSString *> *hiddenKeys;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *menuKeys;
+ (instancetype)shared;
- (BOOL)isHidden:(NSString *)key;
- (void)setHidden:(BOOL)hidden forKey:(NSString *)key;
- (void)applyPreset:(NSString *)preset;
- (void)load;
- (void)save;
- (BOOL)saveWithError:(NSError **)error;
- (NSString *)path;
- (void)addKey:(NSString *)key label:(NSString *)label;
- (NSString *)addMenuKey:(NSString *)key label:(NSString *)label screen:(NSInteger)screen;
- (NSString *)labelForCanvasKey:(NSString *)key;
/// Whether a touch at `point` (points) lands on a control the game draws for
/// the current layout. Keeps the virtual-mouse drag from also turning the
/// view when the finger starts on the joystick or a button.
- (BOOL)touchesControlAtPoint:(CGPoint)point inSize:(CGSize)size;
- (BOOL)isMenuCanvasKey:(NSString *)key;
- (void)setCombination:(nullable NSArray<NSString *> *)keys forKey:(NSString *)key;
- (nullable NSString *)artForKey:(NSString *)key;
- (void)setArt:(nullable NSString *)file forKey:(NSString *)key;
- (nullable NSString *)canvasLabelForKey:(NSString *)key;
- (void)setCanvasLabel:(NSString *)label forKey:(NSString *)key;
- (CGPoint)menuButtonCentre:(NSInteger)index controller:(NSString *)controller;
- (void)setMenuButtonCentre:(CGPoint)centre index:(NSInteger)index controller:(NSString *)controller;
- (void)resetLayout;
@end


@implementation NCLRKeymap
+ (instancetype)shared {
    static NCLRKeymap *keymap;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keymap = [[NCLRKeymap alloc] init];
        [keymap load];
    });
    return keymap;
}

- (NSString *)path {
    return NCLRKeypadPath();
}

- (void)load {
    self.buttonSize = 1.0;
    self.bindings = [@{
        @"forward" : @"W",
        @"back" : @"S",
        @"left" : @"A",
        @"right" : @"D",
        @"jump" : @"Space",
        @"sneak" : @"Shift",
        @"sprint" : @"Ctrl",
        @"attack" : @"MouseLeft",
        @"use" : @"MouseRight",
        @"inventory" : @"E",
        @"chat" : @"T",
        @"pause" : @"Esc",
        @"settings" : @"F1",
        @"debug" : @"F3",
        @"perspective" : @"F5",
        @"offhand" : @"F",
        @"shield" : @"MouseRight",
        @"move" : @"移动",
        NCLRInventoryEscape : @"ESC",
        NCLRPauseEscape : @"ESC",
        NCLRInventoryKeyboard : @"键盘",
        NCLRPauseKeyboard : @"键盘",
    } mutableCopy];
    self.opacity = 0.55;
    self.layoutVersion = 2;
    self.deletedKeys = [NSMutableSet set];
    self.triggerModes = [NSMutableDictionary dictionary];
    self.swipeThroughKeys = [NSMutableSet set];
    self.menuKeys = [NSMutableArray array];
    self.leftHanded = NO;
    self.joystickSprint = NO;
    self.sensitivity = 1.0;
    self.joystickDeadzone = 0.16;
    self.sprintButton = YES;
    self.buttonStyle = 0;
    self.iconLabels = NO;
    self.hiddenKeys = [NSMutableSet setWithArray:@[@"settings", @"debug", @"perspective", @"offhand", @"shield"]];
    self.touchMode = @"crosshair";
    self.splitControls = NO;
    self.dynamicJoystick = NO;
    self.positions = [@{
        NCLRInventoryEscape : @{@"x": @0.057, @"y": @0.066, @"size": @0.092},
        NCLRPauseEscape : @{@"x": @0.057, @"y": @0.066, @"size": @0.092},
        NCLRInventoryKeyboard : @{@"x": @0.18, @"y": @0.066, @"size": @0.092},
        NCLRPauseKeyboard : @{@"x": @0.18, @"y": @0.066, @"size": @0.092},
        @"forward" : @{ @"x" : @0.10, @"y" : @0.80, @"size" : @0.10 },
        @"back" : @{ @"x" : @0.16, @"y" : @0.88, @"size" : @0.08 },
        @"left" : @{ @"x" : @0.07, @"y" : @0.88, @"size" : @0.08 },
        @"right" : @{ @"x" : @0.20, @"y" : @0.74, @"size" : @0.08 },
        @"jump" : @{ @"x" : @0.86, @"y" : @0.78, @"size" : @0.15 },
        @"sneak" : @{ @"x" : @0.72, @"y" : @0.88, @"size" : @0.09 },
        @"sprint" : @{ @"x" : @0.30, @"y" : @0.90, @"size" : @0.07 },
        @"attack" : @{ @"x" : @0.93, @"y" : @0.62, @"size" : @0.13 },
        @"use" : @{ @"x" : @0.78, @"y" : @0.64, @"size" : @0.12 },
        @"inventory" : @{ @"x" : @0.76, @"y" : @0.12, @"size" : @0.065 },
        @"chat" : @{ @"x" : @0.84, @"y" : @0.12, @"size" : @0.065 },
        @"pause" : @{ @"x" : @0.92, @"y" : @0.12, @"size" : @0.065 },
        @"settings" : @{ @"x" : @0.68, @"y" : @0.12, @"size" : @0.060 },
        @"debug" : @{ @"x" : @0.60, @"y" : @0.12, @"size" : @0.055 },
        @"perspective" : @{ @"x" : @0.52, @"y" : @0.12, @"size" : @0.055 },
        @"offhand" : @{ @"x" : @0.44, @"y" : @0.12, @"size" : @0.060 },
        @"shield" : @{ @"x" : @0.36, @"y" : @0.12, @"size" : @0.060 },
        @"keyboard" : @{ @"x" : @0.66, @"y" : @0.12, @"size" : @0.065 },
        @"move" : @{ @"x" : @0.14, @"y" : @0.74, @"size" : @0.28 },
    } mutableCopy];
    NSDictionary *json = NCLRReadKeypadConfiguration();
    NSNumber *size = json[@"buttonSize"];
    if ([size isKindOfClass:[NSNumber class]]) {
        self.buttonSize = MAX(0.5, MIN(2.0, size.doubleValue));
    }
    NSNumber *opacity = json[@"opacity"];
    if ([opacity isKindOfClass:[NSNumber class]]) {
        self.opacity = MAX(0.15, MIN(1.0, opacity.doubleValue));
    }
    NSString *mode = NCLRString(json[@"touchMode"]);
    if (mode.length > 0) {
        self.touchMode = mode;
    }
    NSNumber *splitControls = json[@"splitControls"];
    if ([splitControls isKindOfClass:NSNumber.class]) self.splitControls = splitControls.boolValue;
    NSNumber *dynamic = json[@"dynamicJoystick"];
    if ([dynamic isKindOfClass:[NSNumber class]]) {
        self.dynamicJoystick = dynamic.boolValue;
    }
    NSNumber *left = json[@"leftHanded"];
    if ([left isKindOfClass:[NSNumber class]]) self.leftHanded = left.boolValue;
    NSNumber *joystickSprint = json[@"joystickSprint"];
    if ([joystickSprint isKindOfClass:[NSNumber class]]) self.joystickSprint = joystickSprint.boolValue;
    NSNumber *sensitivity = json[@"sensitivity"];
    if ([sensitivity isKindOfClass:[NSNumber class]]) {
        self.sensitivity = MAX(0.5, MIN(NCLRTouchpadMaximumSensitivity, sensitivity.doubleValue));
    }
    if ([json[@"triggerModes"] isKindOfClass:NSDictionary.class]) {
        self.triggerModes = [json[@"triggerModes"] mutableCopy];
    }
    NSArray *swipeThrough = json[@"swipeThrough"];
    if ([swipeThrough isKindOfClass:NSArray.class]) {
        [self.swipeThroughKeys removeAllObjects];
        for (id key in swipeThrough) {
            if ([key isKindOfClass:NSString.class]) [self.swipeThroughKeys addObject:key];
        }
    }
    NSNumber *deadzone = json[@"joystickDeadzone"];
    if ([deadzone isKindOfClass:[NSNumber class]]) {
        self.joystickDeadzone = MAX(0.05, MIN(0.35, deadzone.doubleValue));
    }
    NSNumber *sprintButton = json[@"sprintButton"];
    if ([sprintButton isKindOfClass:[NSNumber class]]) {
        self.sprintButton = sprintButton.boolValue;
    }
    self.art = [NSMutableDictionary dictionary];
    if ([json[@"art"] isKindOfClass:NSDictionary.class]) {
        for (NSString *key in json[@"art"]) {
            NSString *file = json[@"art"][key];
            if ([file isKindOfClass:NSString.class] && file.length > 0) self.art[key] = file;
        }
    }
    self.combinations = [NSMutableDictionary dictionary];
    if ([json[@"combinations"] isKindOfClass:NSDictionary.class]) {
        for (NSString *key in json[@"combinations"]) {
            NSArray *names = json[@"combinations"][key];
            if (![names isKindOfClass:NSArray.class] || names.count == 0) continue;
            NSMutableArray *clean = [NSMutableArray array];
            for (id name in names) {
                if ([name isKindOfClass:NSString.class] && [name length] > 0) [clean addObject:name];
            }
            if (clean.count) self.combinations[key] = clean;
        }
    }
    self.labels = [NSMutableDictionary dictionary];
    if ([json[@"labels"] isKindOfClass:NSDictionary.class]) {
        for (NSString *key in json[@"labels"]) {
            NSString *text = json[@"labels"][key];
            if ([text isKindOfClass:NSString.class] && text.length > 0) self.labels[key] = text;
        }
    }
    NSMutableDictionary *pairs = [json[@"menuButtons"] isKindOfClass:NSDictionary.class]
        ? [json[@"menuButtons"] mutableCopy] : [NSMutableDictionary dictionary];
    for (NSString *name in pairs.allKeys) {
        if ([pairs[name] isKindOfClass:NSDictionary.class]) pairs[name] = [pairs[name] mutableCopy];
    }
    self.menuButtons = pairs;
    NSNumber *buttonStyle = json[@"buttonStyle"];
    if ([buttonStyle isKindOfClass:[NSNumber class]]) {
        self.buttonStyle = MAX(0, MIN(2, buttonStyle.integerValue));
    }
    NSNumber *iconLabels = json[@"iconLabels"];
    if ([iconLabels isKindOfClass:[NSNumber class]]) {
        self.iconLabels = iconLabels.boolValue;
    }
    NSDictionary *saved = json[@"bindings"];
    if ([saved isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in saved) {
            NSString *value = NCLRString(saved[key]);
            if (key.length > 0 && value.length > 0) {
                self.bindings[key] = value;
            }
        }
    }
    NSDictionary *layout = json[@"layout"];
    if ([layout isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in layout) {
            id value = layout[key];
            if (![value isKindOfClass:NSDictionary.class]) continue;
            NSNumber *x = value[@"x"], *y = value[@"y"], *size = value[@"size"], *width = value[@"width"];
            if (![x isKindOfClass:NSNumber.class] || ![y isKindOfClass:NSNumber.class] ||
                !isfinite(x.doubleValue) || !isfinite(y.doubleValue) ||
                x.doubleValue < 0 || x.doubleValue > 1 || y.doubleValue < 0 || y.doubleValue > 1) continue;
            if (![size isKindOfClass:NSNumber.class] || !isfinite(size.doubleValue)) {
                size = self.positions[key][@"size"] ?: @0.12;
            }
            CGFloat widthValue = [width isKindOfClass:NSNumber.class] && isfinite(width.doubleValue)
                ? width.doubleValue : (NCLRIsMenuKey(key) ? size.doubleValue * 2.2 : size.doubleValue);
            self.positions[key] = @{@"x": x, @"y": y,
                                    @"size": @(MAX(0.045, MIN(0.45, size.doubleValue))),
                                    @"width": @(MAX(0.045, MIN(1.0, widthValue)))};

        }
    }
    NSArray *menuKeys = json[@"menuKeys"];
    if ([menuKeys isKindOfClass:NSArray.class]) {
        [self.menuKeys removeAllObjects];
        for (id raw in menuKeys) {
            if (![raw isKindOfClass:NSDictionary.class]) continue;
            NSString *identifier = NCLRString(raw[@"id"]);
            NSString *screen = NCLRString(raw[@"screen"]);
            NSString *label = NCLRString(raw[@"label"]);
            BOOL validScreen = [screen isEqualToString:@"inventory"] || [screen isEqualToString:@"pause"];
            if (identifier.length == 0 || !validScreen ||
                ![label isKindOfClass:NSString.class] || label.length == 0) continue;
            [self.menuKeys addObject:[@{@"id": identifier, @"screen": screen, @"label": label} mutableCopy]];
            if (self.positions[identifier] == nil) {
                self.positions[identifier] = @{@"x": @0.5, @"y": @0.5,
                                               @"size": @0.12, @"width": @0.12};
            }
        }
    }
    NSArray *deleted = json[@"deletedKeys"];
    if ([deleted isKindOfClass:NSArray.class]) {
        for (id key in deleted) {
            if ([key isKindOfClass:NSString.class]) [self.deletedKeys addObject:key];
        }
    }
    NSArray *hidden = json[@"hidden"];
    if ([hidden isKindOfClass:[NSArray class]]) {
        [self.hiddenKeys removeAllObjects];
        for (NSString *key in hidden) {
            if ([key isKindOfClass:[NSString class]]) [self.hiddenKeys addObject:key];
        }
    }
    // The system-keyboard control is now a persistent, editable overlay.
    [self.hiddenKeys removeObject:@"keyboard"];
    [self.deletedKeys removeObject:@"keyboard"];
    if (self.bindings[@"keyboard"] == nil) {
        self.bindings[@"keyboard"] = @"键盘";
    }
    if (self.positions[@"keyboard"] == nil) {
        self.positions[@"keyboard"] = @{ @"x" : @0.66, @"y" : @0.12,
                                         @"size" : @0.075, @"width" : @0.075 };
    }
    if (self.bindings[@"move"] == nil) {
        self.bindings[@"move"] = @"移动";
    }
    if (self.positions[@"move"] == nil) {
        self.positions[@"move"] = @{ @"x" : @0.16, @"y" : @0.78, @"size" : @0.30 };
    }
}

- (void)addKey:(NSString *)key label:(NSString *)label {
    if (key.length == 0) {
        return;
    }
    if ([key isEqualToString:@"keyboard"]) {
        // The keyboard control ships hidden by default; adding it from the
        // picker means making that control visible and placing it.
        self.bindings[key] = label.length > 0 ? label : @"系统键盘";
        [self.deletedKeys removeObject:key];
        [self.hiddenKeys removeObject:key];
        if (self.positions[key] == nil) {
            self.positions[key] = @{ @"x" : @0.50, @"y" : @0.50,
                                      @"size" : @0.075, @"width" : @0.075 };
        }
        return;
    }
    if ([self.deletedKeys containsObject:key]) {
        [self.deletedKeys removeObject:key];
        return;
    }
    if (self.bindings[key] != nil) {
        return;
    }
    self.bindings[key] = label.length > 0 ? label : key;
    self.positions[key] = @{ @"x" : @0.50, @"y" : @0.50, @"size" : @0.12, @"width" : @0.12 };
}

- (NSString *)addMenuKey:(NSString *)key label:(NSString *)label screen:(NSInteger)screen {
    NSString *screenName = screen == 1 ? @"inventory" : @"pause";
    NSString *identifier = [NSString stringWithFormat:@"menu.%@.%@",
                            screenName, NSUUID.UUID.UUIDString.lowercaseString];
    NSDictionary *item = @{@"id": identifier, @"screen": screenName,
                           @"label": label.length > 0 ? label : key,
                           @"x": @0.50, @"y": @0.30,
                           @"size": @0.12, @"width": @0.12};
    [self.menuKeys addObject:[item mutableCopy]];
    self.positions[identifier] = @{@"x": @0.50, @"y": @0.30,
                                   @"size": @0.12, @"width": @0.12};
    return identifier;
}

- (BOOL)isMenuCanvasKey:(NSString *)key {
    for (NSDictionary *item in self.menuKeys) {
        if ([item[@"id"] isEqual:key]) return YES;
    }
    return NO;
}

- (NSString *)labelForCanvasKey:(NSString *)key {
    for (NSDictionary *item in self.menuKeys) {
        if ([item[@"id"] isEqual:key]) return item[@"label"];
    }
    return self.bindings[key] ?: key;
}

- (BOOL)touchesControlAtPoint:(CGPoint)point inSize:(CGSize)size {
    if (size.width < 1.0 || size.height < 1.0) return NO;
    CGFloat scale = MAX(0.5, MIN(2.0, self.buttonSize));
    // A dynamic joystick may be started anywhere in its half of the lower
    // screen, while the saved `move` rect only names its resting place.
    BOOL joystickSide = self.leftHanded ? point.x > size.width * 0.5
                                       : point.x < size.width * 0.5;
    if (self.dynamicJoystick && joystickSide && point.y > size.height * 0.35) {
        return YES;
    }
    for (NSString *key in self.positions) {
        if ([self.hiddenKeys containsObject:key] || [self.deletedKeys containsObject:key]) continue;
        if (NCLRIsMenuKey(key)) continue;
        NSDictionary *position = self.positions[key];
        if (![position isKindOfClass:NSDictionary.class]) continue;
        CGFloat x = [position[@"x"] doubleValue];
        CGFloat y = [position[@"y"] doubleValue];
        CGFloat side = [position[@"size"] doubleValue];
        CGFloat width = [position[@"width"] doubleValue];
        if (width <= 0.0) width = side;
        CGFloat w = MAX(width, side) * size.height * scale;
        CGFloat h = side * size.height * scale;
        CGFloat cx = (self.leftHanded ? 1.0 - x : x) * size.width;
        CGFloat cy = y * size.height;
        CGRect box = CGRectInset(CGRectMake(cx - w * 0.5, cy - h * 0.5, w, h), -6.0, -6.0);
        if (CGRectContainsPoint(box, point)) return YES;
    }
    return NO;
}

- (void)resetLayout {
    [self.deletedKeys removeAllObjects];
    [self.menuKeys removeAllObjects];
    self.positions = [@{
        NCLRInventoryEscape : @{@"x": @0.057, @"y": @0.066, @"size": @0.092},
        NCLRPauseEscape : @{@"x": @0.057, @"y": @0.066, @"size": @0.092},
        NCLRInventoryKeyboard : @{@"x": @0.18, @"y": @0.066, @"size": @0.092},
        NCLRPauseKeyboard : @{@"x": @0.18, @"y": @0.066, @"size": @0.092},
        @"forward" : @{ @"x" : @0.10, @"y" : @0.80, @"size" : @0.10 },
        @"back" : @{ @"x" : @0.16, @"y" : @0.88, @"size" : @0.08 },
        @"left" : @{ @"x" : @0.07, @"y" : @0.88, @"size" : @0.08 },
        @"right" : @{ @"x" : @0.20, @"y" : @0.74, @"size" : @0.08 },
        @"jump" : @{ @"x" : @0.86, @"y" : @0.78, @"size" : @0.15 },
        @"sneak" : @{ @"x" : @0.72, @"y" : @0.88, @"size" : @0.09 },
        @"sprint" : @{ @"x" : @0.30, @"y" : @0.90, @"size" : @0.07 },
        @"attack" : @{ @"x" : @0.93, @"y" : @0.62, @"size" : @0.13 },
        @"use" : @{ @"x" : @0.78, @"y" : @0.64, @"size" : @0.12 },
        @"inventory" : @{ @"x" : @0.76, @"y" : @0.12, @"size" : @0.065 },
        @"chat" : @{ @"x" : @0.84, @"y" : @0.12, @"size" : @0.065 },
        @"pause" : @{ @"x" : @0.92, @"y" : @0.12, @"size" : @0.065 },
        @"settings" : @{ @"x" : @0.68, @"y" : @0.12, @"size" : @0.060 },
        @"debug" : @{ @"x" : @0.60, @"y" : @0.12, @"size" : @0.055 },
        @"perspective" : @{ @"x" : @0.52, @"y" : @0.12, @"size" : @0.055 },
        @"offhand" : @{ @"x" : @0.44, @"y" : @0.12, @"size" : @0.060 },
        @"shield" : @{ @"x" : @0.36, @"y" : @0.12, @"size" : @0.060 },
        @"keyboard" : @{ @"x" : @0.66, @"y" : @0.12, @"size" : @0.065 },
        @"move" : @{ @"x" : @0.14, @"y" : @0.74, @"size" : @0.28 },
    } mutableCopy];
    [self.hiddenKeys setSet:[NSSet setWithArray:@[@"settings", @"debug", @"perspective", @"offhand", @"shield"]]];
    [self.swipeThroughKeys removeAllObjects];
}

- (BOOL)isHidden:(NSString *)key {
    return [self.hiddenKeys containsObject:key];
}

- (void)setHidden:(BOOL)hidden forKey:(NSString *)key {
    if (key.length == 0) return;
    if (hidden) {
        [self.hiddenKeys addObject:key];
    } else {
        [self.hiddenKeys removeObject:key];
    }
}

- (void)applyPreset:(NSString *)preset {
    NSDictionary *inventoryEscape = self.positions[NCLRInventoryEscape];
    NSDictionary *pauseEscape = self.positions[NCLRPauseEscape];
    NSDictionary *inventoryKeyboard = self.positions[NCLRInventoryKeyboard];
    NSDictionary *pauseKeyboard = self.positions[NCLRPauseKeyboard];
    if ([preset isEqualToString:@"classic"]) {
        self.positions = [@{
            @"forward" : @{ @"x" : @0.13, @"y" : @0.76, @"size" : @0.16 },
            @"back" : @{ @"x" : @0.24, @"y" : @0.86, @"size" : @0.10 },
            @"left" : @{ @"x" : @0.08, @"y" : @0.86, @"size" : @0.10 },
            @"right" : @{ @"x" : @0.24, @"y" : @0.66, @"size" : @0.10 },
            @"jump" : @{ @"x" : @0.92, @"y" : @0.78, @"size" : @0.16 },
            @"sneak" : @{ @"x" : @0.81, @"y" : @0.88, @"size" : @0.10 },
            @"sprint" : @{ @"x" : @0.72, @"y" : @0.78, @"size" : @0.10 },
            @"attack" : @{ @"x" : @0.80, @"y" : @0.62, @"size" : @0.16 },
            @"use" : @{ @"x" : @0.92, @"y" : @0.48, @"size" : @0.16 },
            @"inventory" : @{ @"x" : @0.72, @"y" : @0.95, @"size" : @0.08 },
            @"chat" : @{ @"x" : @0.84, @"y" : @0.12, @"size" : @0.065 },
            @"pause" : @{ @"x" : @0.92, @"y" : @0.12, @"size" : @0.065 },
            @"settings" : @{ @"x" : @0.68, @"y" : @0.12, @"size" : @0.060 },
            @"debug" : @{ @"x" : @0.60, @"y" : @0.12, @"size" : @0.055 },
            @"perspective" : @{ @"x" : @0.52, @"y" : @0.12, @"size" : @0.055 },
            @"offhand" : @{ @"x" : @0.44, @"y" : @0.12, @"size" : @0.060 },
            @"shield" : @{ @"x" : @0.36, @"y" : @0.12, @"size" : @0.060 },
            @"keyboard" : @{ @"x" : @0.66, @"y" : @0.12, @"size" : @0.065 },
            @"move" : @{ @"x" : @0.16, @"y" : @0.78, @"size" : @0.30 },
        } mutableCopy];
        [self.hiddenKeys removeAllObjects];
    } else {
        [self resetLayout];
        if ([preset isEqualToString:@"minimal"]) {
            [self.hiddenKeys addObjectsFromArray:@[@"chat", @"inventory"]];
        }
    }
    if (inventoryEscape) self.positions[NCLRInventoryEscape] = inventoryEscape;
    if (pauseEscape) self.positions[NCLRPauseEscape] = pauseEscape;
    if (inventoryKeyboard) self.positions[NCLRInventoryKeyboard] = inventoryKeyboard;
    if (pauseKeyboard) self.positions[NCLRPauseKeyboard] = pauseKeyboard;
}

- (void)save {
    [self saveWithError:nil];
}

- (BOOL)saveWithError:(NSError **)error {
    NSMutableDictionary *json = NCLRReadRawKeymap();
    [json removeObjectForKey:@"invertY"];
    [json removeObjectForKey:@"useOnce"];
    json[@"layoutVersion"] = @(self.layoutVersion);
    json[@"buttonSize"] = @(self.buttonSize);
    json[@"opacity"] = @(self.opacity);
    json[@"touchMode"] = self.touchMode ?: @"crosshair";
    json[@"splitControls"] = @(self.splitControls);
    json[@"dynamicJoystick"] = @(self.dynamicJoystick);
    json[@"leftHanded"] = @(self.leftHanded);
    json[@"joystickSprint"] = @(self.joystickSprint);
    json[@"sensitivity"] = @(self.sensitivity);
    json[@"joystickDeadzone"] = @(self.joystickDeadzone);
    json[@"sprintButton"] = @(self.sprintButton);
    json[@"buttonStyle"] = @(self.buttonStyle);
    json[@"menuButtons"] = self.menuButtons ?: @{};
    json[@"labels"] = self.labels ?: @{};
    json[@"combinations"] = self.combinations ?: @{};
    json[@"art"] = self.art ?: @{};
    json[@"iconLabels"] = @(self.iconLabels);
    json[@"hidden"] = self.hiddenKeys.allObjects ?: @[];
    json[@"deletedKeys"] = self.deletedKeys.allObjects ?: @[];
    json[@"menuKeys"] = self.menuKeys ?: @[];
    json[@"bindings"] = self.bindings ?: @{};
    json[@"layout"] = self.positions ?: @{};
    json[@"triggerModes"] = self.triggerModes ?: @{};
    json[@"swipeThrough"] = self.swipeThroughKeys.allObjects ?: @[];
    NSData *data = [NSJSONSerialization dataWithJSONObject:json
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:error];
    return data && [data writeToFile:self.path options:NSDataWritingAtomic error:error];
}

- (nullable NSString *)artForKey:(NSString *)key {
    return key.length ? self.art[key] : nil;
}

- (void)setArt:(nullable NSString *)file forKey:(NSString *)key {
    if (key.length == 0) return;
    if (file.length == 0) [self.art removeObjectForKey:key];
    else self.art[key] = file;
    [self save];
}

- (void)setCombination:(nullable NSArray<NSString *> *)keys forKey:(NSString *)key {
    if (key.length == 0) return;
    if (keys.count == 0) [self.combinations removeObjectForKey:key];
    else self.combinations[key] = [keys subarrayWithRange:NSMakeRange(0, MIN(keys.count, (NSUInteger)4))];
    [self save];
}

- (nullable NSString *)canvasLabelForKey:(NSString *)key {
    return key.length ? self.labels[key] : nil;
}

- (void)setCanvasLabel:(NSString *)label forKey:(NSString *)key {
    if (key.length == 0) return;
    NSString *text = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) [self.labels removeObjectForKey:key];
    else self.labels[key] = [text substringToIndex:MIN(text.length, (NSUInteger)12)];
    [self save];
}

/// Where the menu pointer's button (0 L, 1 R) sits for one controller; the
/// engine's own default when the player has not arranged it.
- (CGPoint)menuButtonCentre:(NSInteger)index controller:(NSString *)controller {
    NSDictionary *pair = self.menuButtons[controller ?: @"touchpad"];
    NSArray *point = [pair[index == 0 ? @"l" : @"r"] isKindOfClass:NSArray.class]
        ? pair[index == 0 ? @"l" : @"r"] : nil;
    if (point.count == 2) {
        return CGPointMake([point[0] doubleValue], [point[1] doubleValue]);
    }
    return index == 0 ? CGPointMake(0.88, 0.42) : CGPointMake(0.95, 0.42);
}

- (void)setMenuButtonCentre:(CGPoint)centre index:(NSInteger)index controller:(NSString *)controller {
    NSString *name = controller ?: @"touchpad";
    NSMutableDictionary *pair = [self.menuButtons[name] isKindOfClass:NSMutableDictionary.class]
        ? self.menuButtons[name] : [NSMutableDictionary dictionary];
    pair[index == 0 ? @"l" : @"r"] = @[@(centre.x), @(centre.y)];
    self.menuButtons[name] = pair;
    [self save];
}
@end

@interface NCLRGameLaunchCoordinator : NSObject
+ (int)runFromWindow:(UIWindow *)launcherWindow resources:(NSString *)resources
            gameHome:(NSString *)game sessionPath:(NSString *)sessionPath;
@end

@implementation NCLRGameLaunchCoordinator
+ (int)runFromWindow:(UIWindow *)launcherWindow resources:(NSString *)resources
            gameHome:(NSString *)game sessionPath:(NSString *)sessionPath {
    NSFileManager *files = NSFileManager.defaultManager;
    UIWindowScene *overlayScene = launcherWindow.windowScene;
    NSInteger screenLimit = launcherWindow.screen.maximumFramesPerSecond;
    BOOL highRefresh = screenLimit >= 120 && !NSProcessInfo.processInfo.isLowPowerModeEnabled;
    setenv("HORIZON_IOS_FPS", highRefresh ? "120" : "60", 1);
    unsetenv("HORIZON_NO_AUDIO");
    NCLRGameAudioActive = YES;
    NCLRConfigureAudioSessionForMixing();
    setenv("HORIZON_NO_DISCORD", "1", 1);
    // This call starts winit only now. The patched winit attaches to the
    // already-running UIApplication and drives its loop without a second
    // UIApplicationMain.
    launcherWindow.userInteractionEnabled = NO;
    [launcherWindow resignKeyWindow];
    launcherWindow.hidden = YES;
    NCLRDisplayCadence *cadence = [NCLRDisplayCadence new];
    CADisplayLink *display = [CADisplayLink displayLinkWithTarget:cadence selector:@selector(displayTick:)];
    display.preferredFrameRateRange = highRefresh ? CAFrameRateRangeMake(80, 120, 120)
                                                 : CAFrameRateRangeMake(30, 60, 60);
    [display addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    NCLRInputPreferences *input = NCLRInputPreferences.shared;
    if (input.gyroEnabled) {
        [NCLRGyro.shared startWithScene:launcherWindow.windowScene
                            sensitivity:input.gyroSensitivity
                                invertX:input.gyroInvertX
                                invertY:input.gyroInvertY];
    }
    // The engine reports load failures on stderr; on a phone that goes to the
    // system log, which the person cannot read. Keep a copy beside the game
    // files so a failing world can be diagnosed from the device.
    NSString *engineLog = [NCLRDocuments() stringByAppendingPathComponent:@"engine.log"];
    NSString *previousLog = [engineLog stringByAppendingString:@".previous"];
    fflush(stdout);
    fflush(stderr);
    if (rename(engineLog.fileSystemRepresentation, previousLog.fileSystemRepresentation) != 0 &&
        errno != ENOENT) {
        NCLRLog(@"engine: could not preserve previous log (errno %d), appending", errno);
    }
    int logHandle = open(engineLog.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (logHandle >= 0) {
        dup2(logHandle, STDOUT_FILENO);
        dup2(logHandle, STDERR_FILENO);
        close(logHandle);
        fprintf(stderr, "NCLR engine start %s\n", NSDate.date.description.UTF8String);
        fflush(stderr);
    }
    unsetenv("NCLR_MENU_CURSOR_PNG");
    unsetenv("NCLR_MENU_CURSOR_SIZE_POINTS");
    if (input.mouseCursorStyle != NCLRMouseCursorSystem) {
        NSURL *custom = NCLRCustomMouseCursorURL();
        BOOL ownImage = input.mouseCursorStyle == NCLRMouseCursorCustom && NCLRReadMouseCursorPNG(custom);
        NSURL *bundled = [NSBundle.mainBundle URLForResource:@"NCLRMenuCursor" withExtension:@"png"];
        if (!ownImage && NCLRCursorImageIsDot(bundled)) {
            // The package still carries the old dot (or no cursor at all): draw
            // the Windows arrow instead, so the pointer is a pointer.
            bundled = NCLRArrowCursorURL();
        }
        NSURL *cursor = ownImage ? custom : bundled;
        if (cursor) {
            setenv("NCLR_MENU_CURSOR_PNG", cursor.fileSystemRepresentation, 1);
            if (!ownImage && UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
                // 9 points reads as a pointer and stays out of the way.
                setenv("NCLR_MENU_CURSOR_SIZE_POINTS", "9", 1);
            }
        }
    }
    [XYCLLaunchOverlay beginInScene:overlayScene gameVersion:resources.lastPathComponent];
    NCLRHardwareGameActive = YES;
    [[NCLRHardwareInput shared] start];
    // The engine picks HDR10 whenever the surface's colorspaces list it, and an
    // SDR panel can still list it; on those screens the HDR10 frame presented
    // black. "off" matches no HDR output name, so the renderer stays SDR.
    BOOL displayHDR = NCLRDisplayOffersHDR();
    if (displayHDR) {
        unsetenv("HORIZON_HDR_OUTPUT");
    } else {
        setenv("HORIZON_HDR_OUTPUT", "off", 1);
    }
    NCLRLog(@"engine start: resources=%@ display_hdr=%d refresh=%ld",
            resources.lastPathComponent, displayHDR, (long)screenLimit);
    if (NCLRLegacyTouchDispatch()) {
        NCLRLog(@"touch diag: engine entry dispatchDepth=%lu", (unsigned long)NCLRLegacyUIKitDispatchDepth);
    }
    if (nclr_direct_install) nclr_direct_install(NCLRInviteAction);
    id background = [NSNotificationCenter.defaultCenter
        addObserverForName:UIApplicationDidEnterBackgroundNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (nclr_direct_background) nclr_direct_background();
        }];
    int result = horizon_ios_run(resources.UTF8String, game.UTF8String);
    [XYCLLaunchOverlay end];
    [NSNotificationCenter.defaultCenter removeObserver:background];
    unsetenv("NCLR_MENU_CURSOR_PNG");
    unsetenv("NCLR_MENU_CURSOR_SIZE_POINTS");
    unsetenv("HORIZON_IOS_TOUCH_CONTROLLER");
    NCLRLog(@"engine returned %d", result);
    NCLRHardwareGameActive = NO;
    [NCLRHardwareInput.shared refreshPointerLock];
    [NCLRHardwareInput.shared stop];
    [NCLRGyro.shared stop];
    [display invalidate];
    unsetenv("HORIZON_SESSION_FILE");
    [files removeItemAtPath:sessionPath error:nil];
    NCLRGameAudioActive = NO;
    // Hand the output back so a player that was paused by the game (Apple
    // Music, a picture-in-picture video) can resume the moment it closes.
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:nil];
    launcherWindow.userInteractionEnabled = YES;
    [launcherWindow makeKeyAndVisible];
    return result;
}
@end
#pragma mark - Root

typedef void (^NCLRResourceReport)(NSString *line, float progress);

static NSString *NCLRDownloadByteCount(unsigned long long bytes) {
    return bytes ? [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile] : @"0 B";
}

static BOOL NCLRValidResourceMetadata(id metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return NO;
    NSString *address = NCLRString(metadata[@"url"]);
    NSURL *url = address.length ? [NSURL URLWithString:address] : nil;
    NSNumber *size = metadata[@"size"];
    return [url.scheme.lowercaseString isEqualToString:@"https"] && url.host.length &&
           NCLRIsResourceSHA1(NCLRString(metadata[@"sha1"])) &&
           [size isKindOfClass:NSNumber.class] && size.longLongValue > 0 &&
           size.unsignedLongLongValue <= UINT32_MAX;
}

static NSDictionary *NCLRParseResourceVersion(NSData *data) {
    id version = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![version isKindOfClass:NSDictionary.class] || ![NCLRString(version[@"id"]) isEqualToString:@"26.3"]) return nil;
    id downloads = version[@"downloads"];
    if (![downloads isKindOfClass:NSDictionary.class] || !NCLRValidResourceMetadata(downloads[@"client"]) ||
        !NCLRValidResourceMetadata(version[@"assetIndex"])) return nil;
    return version;
}

static NSString *NCLRResourceObjectPath(NSString *objects, NSString *hash) {
    return [[objects stringByAppendingPathComponent:[hash substringToIndex:2]] stringByAppendingPathComponent:hash];
}

/// First-run resource preparation: official jar and assets in, hzr-device out.
/// Runs on a background queue; progress strings go back to the main queue.
@implementation NCLRResourcePreparer {
    dispatch_queue_t _queue;
}
+ (instancetype)shared {
    static NCLRResourcePreparer *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[NCLRResourcePreparer alloc] init]; });
    return shared;
}
- (instancetype)init {
    self = [super init];
    if (self) _queue = dispatch_queue_create("dev.zrxmaxlnx.nclr.prepare", DISPATCH_QUEUE_SERIAL);
    return self;
}
- (void)cancel {
    if (!self.preparing || !self.cancellable || self.cancelRequested) return;
    self.cancelRequested = YES;
    [self.downloader invalidate];
}

- (NSDictionary *)resourceVersionInCache:(NSString *)cache
                                  report:(NCLRResourceReport)report error:(NSString **)error {
    NSString *path = [cache stringByAppendingPathComponent:@"version-26.3.plist"];
    NSDictionary *record = [NSDictionary dictionaryWithContentsOfFile:path];
    NSData *bytes = [record[@"bytes"] isKindOfClass:NSData.class] ? record[@"bytes"] : nil;
    NSString *sha1 = NCLRString(record[@"sha1"]);
    NSDictionary *cached = NCLRIsResourceSHA1(sha1) && NCLRResourceDataMatches(bytes, sha1, nil)
        ? NCLRParseResourceVersion(bytes) : nil;
    NSDate *modified = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil] fileModificationDate];
    NSTimeInterval age = -modified.timeIntervalSinceNow;
    if (cached && modified && age >= 0 && age < 6 * 60 * 60) return cached;

    report(@"读取 Mojang 版本清单…", 0.01);
    NSURL *manifestURL = [NSURL URLWithString:@"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"];
    NSError *problem = nil;
    NSData *manifestData = [self.downloader fetchResource:manifestURL toPath:nil sha1:nil size:nil
                                             preferMirror:NO usedMirror:NULL progress:nil error:&problem];
    id manifest = manifestData ? [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil] : nil;
    id versions = [manifest isKindOfClass:NSDictionary.class] ? manifest[@"versions"] : nil;
    for (id entry in [versions isKindOfClass:NSArray.class] ? versions : @[]) {
        if (![entry isKindOfClass:NSDictionary.class] || ![NCLRString(entry[@"id"]) isEqualToString:@"26.3"]) continue;
        NSString *expected = NCLRString(entry[@"sha1"]);
        NSString *address = NCLRString(entry[@"url"]);
        if (!NCLRIsResourceSHA1(expected) || !address.length) break;
        report(@"读取 26.3 版本信息…", 0.02);
        NSData *versionData = [self.downloader fetchResource:[NSURL URLWithString:address] toPath:nil
                        sha1:expected size:nil preferMirror:NO usedMirror:NULL progress:nil error:&problem];
        NSDictionary *version = NCLRParseResourceVersion(versionData);
        if (version) {
            [@{@"sha1": expected, @"bytes": versionData} writeToFile:path atomically:YES];
            return version;
        }
        break;
    }

    if (cached && !self.cancelRequested) {
        NCLRLog(@"resource metadata: reused validated 26.3 cache (%@)", problem.localizedDescription ?: @"invalid version data");
        report(@"暂时无法刷新版本信息，使用已校验的缓存…", 0.02);
        return cached;
    }
    if (error) *error = problem.localizedDescription ?: @"Mojang 版本清单或 26.3 版本信息无效";
    return nil;
}

- (NSData *)prepareFile:(NSString *)path metadata:(NSDictionary *)metadata preferMirror:(BOOL)preferMirror
             startValue:(float)startValue endValue:(float)endValue
                 report:(NCLRResourceReport)report error:(NSString **)error {
    NSString *name = path.lastPathComponent;
    NSString *hash = metadata[@"sha1"];
    NSNumber *size = metadata[@"size"];
    report([NSString stringWithFormat:@"校验本地 %@…", name], startValue);
    NSData *cached = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (NCLRResourceDataMatches(cached, hash, size)) return cached;

    __block NSTimeInterval lastReport = 0;
    __block NSTimeInterval lastChange = NSProcessInfo.processInfo.systemUptime;
    __block unsigned long long previousBytes = 0;
    __block NSString *previousHost = nil;
    BOOL usedMirror = NO;
    NSError *problem = nil;
    NSData *data = [self.downloader fetchResource:[NSURL URLWithString:metadata[@"url"]] toPath:path sha1:hash size:size
                                      preferMirror:preferMirror usedMirror:&usedMirror
                                          progress:^(unsigned long long bytes, NSString *host) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        BOOL sourceChanged = ![previousHost isEqualToString:host];
        if (bytes != previousBytes || sourceChanged) lastChange = now;
        previousBytes = bytes;
        previousHost = host;
        if (!sourceChanged && now - lastReport < 0.25) return;
        lastReport = now;
        NSString *source = [host isEqualToString:@"bmclapi2.bangbang93.com"] ? @"BMCLAPI" : @"官方";
        NSString *line;
        if (bytes == size.unsignedLongLongValue) {
            line = [NSString stringWithFormat:@"校验并保存 %@…", name];
        } else if (now - lastChange >= 4.0) {
            line = [NSString stringWithFormat:@"等待 %@ 响应 · %@", source, name];
        } else {
            line = [NSString stringWithFormat:@"下载 %@ · %@ / %@ · %@", name, NCLRDownloadByteCount(bytes),
                    NCLRDownloadByteCount(size.unsignedLongLongValue), source];
        }
        double fraction = (double)bytes / size.unsignedLongLongValue;
        report(line, startValue + (endValue - startValue) * fraction);
    } error:&problem];
    if (data) NCLRLog(@"resource %@ downloaded from %@", name, usedMirror ? @"BMCLAPI" : @"Mojang");
    else if (error) *error = problem.localizedDescription;
    return data;
}

- (void)prepareWithProgress:(void (^)(NSString *))progress
                 completion:(void (^)(NSString *))completion {
    if (self.preparing) return;
    self.preparing = YES;
    // Generating the tables from the jar takes minutes on a phone; a locked
    // screen would suspend the app and stall it, so keep the display awake.
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    self.cancellable = YES;
    self.cancelRequested = NO;
    id mirrorValue = [NSUserDefaults.standardUserDefaults objectForKey:kNCLRResourceMirrorKey];
    BOOL preferMirror = mirrorValue == nil ? YES : [NSUserDefaults.standardUserDefaults boolForKey:kNCLRResourceMirrorKey];
    NSInteger concurrency = NCLRResourceDownloadConcurrency();
    self.progressValue = 0;
    self.lastLine = @"准备游戏资源";
    self.downloader = [[NCLRResourceDownloader alloc] initWithConcurrency:concurrency];

    dispatch_async(_queue, ^{
        void (^finish)(NSString *) = ^(NSString *error) {
            [self.downloader invalidate];
            self.downloader = nil;
            if (error && !self.cancelRequested) NCLRLog(@"resource preparation failed: %@", error);
            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *result = self.cancelRequested ? @"下载已取消" : error;
                UIApplication.sharedApplication.idleTimerDisabled = NO;
                self.cancellable = NO;
                self.preparing = NO;
                self.lastLine = result ?: @"资源准备完成";
                if (!result) self.progressValue = 1.0;
                [[NSNotificationCenter defaultCenter] postNotificationName:NCLRPrepareFinishedNotification
                                                                    object:self userInfo:@{@"status": self.lastLine}];
                if (completion) completion(result);
            });
        };
        void (^report)(NSString *, float) = ^(NSString *line, float value) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.cancelRequested) return;
                self.lastLine = line;
                self.progressValue = value;
                [[NSNotificationCenter defaultCenter] postNotificationName:NCLRPrepareProgressNotification
                                                                    object:self userInfo:@{@"line": line}];
                if (progress) progress(line);
            });
        };
        NSString *cache = [NCLRDocuments() stringByAppendingPathComponent:@".nclr-cache"];
        NSString *jarPath = [cache stringByAppendingPathComponent:@"client.jar"];
        NSString *indexPath = [cache stringByAppendingPathComponent:@"index.json"];
        NSString *objects = [cache stringByAppendingPathComponent:@"objects"];
        NSString *out = [NCLRDocuments() stringByAppendingPathComponent:@"horizon-client/26.3"];
        NCLRCreateDirectory(cache);
        NCLRCreateDirectory(objects);
        NSError *netError = nil;

        report(@"准备 Minecraft 26.3 基础包…", 0.01);
        if (!XYCLNetEnsureBasePackage(cache, ^(NSString *line, float value) {
            report(line, 0.01f + 0.86f * MAX(0.0f, MIN(1.0f, value)));
        }, ^BOOL{
            return self.cancelRequested;
        }, &netError)) {
            finish(netError.localizedDescription ?: @"Minecraft 26.3 基础包准备失败");
            return;
        }
        if (self.cancelRequested) { finish(@"下载已取消"); return; }
        NSData *indexData = [NSData dataWithContentsOfFile:indexPath options:NSDataReadingMappedIfSafe error:nil];
        if (!indexData.length || ![[NSFileManager defaultManager] fileExistsAtPath:jarPath]) {
            finish(@"Minecraft 26.3 基础包不完整，请重试");
            return;
        }
        id index = [NSJSONSerialization JSONObjectWithData:indexData options:0 error:nil];
        NSDictionary *objectsMap = [index isKindOfClass:NSDictionary.class] ? index[@"objects"] : nil;
        if (![objectsMap isKindOfClass:NSDictionary.class] || objectsMap.count == 0) {
            finish(@"资源索引缺少资源列表");
            return;
        }
        NSArray<NSString *> *names = [objectsMap.allKeys sortedArrayUsingSelector:@selector(compare:)];
        NSMutableDictionary<NSString *, NSNumber *> *sizes = [NSMutableDictionary dictionary];
        for (NSString *name in names) {
            id object = objectsMap[name];
            NSString *hash = [object isKindOfClass:NSDictionary.class] ? NCLRString(object[@"hash"]) : nil;
            NSNumber *size = hash ? object[@"size"] : nil;
            if (!NCLRIsResourceSHA1(hash) || ![size isKindOfClass:NSNumber.class] ||
                size.longLongValue < 0 || size.unsignedLongLongValue > UINT32_MAX ||
                (sizes[hash] && ![sizes[hash] isEqualToNumber:size])) {
                finish(@"资源索引中的校验值或文件大小无效");
                return;
            }
            sizes[hash] = size;
        }

        NCLRLog(@"resource objects starting: source=%@, concurrency=%ld",
                preferMirror ? @"BMCLAPI" : @"Mojang", (long)concurrency);
        NSMutableArray<NSString *> *pending = [NSMutableArray array];
        unsigned long long totalBytes = 0;
        unsigned long long cachedBytes = 0;
        NSUInteger scanned = 0;
        NSTimeInterval lastScanReport = 0;
        for (NSString *hash in sizes) {
            @autoreleasepool {
                if (self.cancelRequested) { finish(@"下载已取消"); return; }
                NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
                if (now - lastScanReport >= 0.25) {
                    report([NSString stringWithFormat:@"校验本地资源缓存 %lu/%lu…",
                            (unsigned long)scanned, (unsigned long)sizes.count], 0.88f);
                    lastScanReport = now;
                }
                scanned++;
                NSNumber *size = sizes[hash];
                totalBytes += size.unsignedLongLongValue;
                NSData *cached = [NSData dataWithContentsOfFile:NCLRResourceObjectPath(objects, hash)
                                                       options:NSDataReadingMappedIfSafe error:nil];
                if (NCLRResourceDataMatches(cached, hash, size)) cachedBytes += size.unsignedLongLongValue;
                else [pending addObject:hash];
            }
        }
        [pending sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [sizes[b] compare:sizes[a]];
        }];

        NSLock *state = [NSLock new];
        NSUInteger cachedCount = sizes.count - pending.count;
        __block NSUInteger done = cachedCount;
        __block NSUInteger mirrorCount = 0, officialCount = 0;
        __block unsigned long long transferred = 0;
        __block unsigned long long wireBytes = 0;
        NSMutableDictionary<NSString *, NSNumber *> *inFlight = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSError *> *failures = [NSMutableDictionary dictionary];
        __block NSUInteger consecutiveFailures = 0;
        __block BOOL halted = NO;
        __block NSError *lastFailure = nil;
        __block BOOL retrying = NO;
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        __block NSTimeInterval lastByteAt = started, lastSampleAt = started, lastUpdate = 0;
        __block unsigned long long lastSampleBytes = 0;
        __block double speed = 0;
        unsigned long long expectedBytes = totalBytes;
        unsigned long long bytesOnDisk = cachedBytes;
        // Call while holding state, or between batches when no workers are active.
        void (^reportAssets)(NSTimeInterval) = ^(NSTimeInterval now) {
            if (now - lastSampleAt >= 0.8) {
                double instantaneous = (wireBytes - lastSampleBytes) / (now - lastSampleAt);
                speed = lastSampleBytes ? 0.55 * instantaneous + 0.45 * speed : instantaneous;
                lastSampleAt = now;
                lastSampleBytes = wireBytes;
            }
            float fraction = expectedBytes ? (double)(bytesOnDisk + transferred) / expectedBytes : (double)done / sizes.count;
            NSString *activity = now - lastByteAt >= 4.0 ? @"等待服务器数据" : @"连接服务器";
            if (now - lastByteAt < 4.0 && wireBytes > 0 && speed >= 1.0) {
                activity = [NSString stringWithFormat:@"%@/s", NCLRDownloadByteCount((unsigned long long)speed)];
            }
            NSString *line = [NSString stringWithFormat:@"%@ %lu/%lu · %@ · %.1f%%",
                    retrying ? @"补下载资源" : @"下载资源", (unsigned long)done,
                    (unsigned long)sizes.count, activity, 100.0 * fraction];
            if (preferMirror) {
                line = [line stringByAppendingFormat:@"\nBMCLAPI %lu / 官方 %lu",
                        (unsigned long)mirrorCount, (unsigned long)officialCount];
            }
            report(line, 0.88 + 0.03 * fraction);
        };
        void (^downloadBatch)(NSArray<NSString *> *, NSInteger) = ^(NSArray<NSString *> *batch, NSInteger limit) {
            NSOperationQueue *assetQueue = [NSOperationQueue new];
            assetQueue.maxConcurrentOperationCount = limit;
            for (NSString *hash in batch) {
                [assetQueue addOperationWithBlock:^{
                    @autoreleasepool {
                        [state lock];
                        BOOL stopped = halted || self.cancelRequested;
                        [state unlock];
                        if (stopped) return;
                        NSString *prefix = [hash substringToIndex:2];
                        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
                            @"https://resources.download.minecraft.net/%@/%@", prefix, hash]];
                        NSError *problem = nil;
                        BOOL usedMirror = NO;
                        NSData *data = [self.downloader fetchResource:url
                            toPath:NCLRResourceObjectPath(objects, hash) sha1:hash size:sizes[hash]
                            preferMirror:preferMirror usedMirror:&usedMirror
                            progress:^(unsigned long long bytes, NSString *host) {
                                [state lock];
                                unsigned long long previous = inFlight[hash].unsignedLongLongValue;
                                NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
                                if (bytes > previous) {
                                    wireBytes += bytes - previous;
                                    lastByteAt = now;
                                }
                                inFlight[hash] = @(bytes);
                                if (now - lastUpdate >= 0.25) {
                                    lastUpdate = now;
                                    reportAssets(now);
                                }
                                [state unlock];
                            } error:&problem];

                        [state lock];
                        [inFlight removeObjectForKey:hash];
                        if (data) {
                            [failures removeObjectForKey:hash];
                            consecutiveFailures = 0;
                            done++;
                            if (usedMirror) mirrorCount++;
                            else officialCount++;
                            transferred += data.length;
                            if (done == sizes.count) reportAssets(NSProcessInfo.processInfo.systemUptime);
                        } else if (!self.cancelRequested) {
                            failures[hash] = problem;
                            lastFailure = problem;
                            consecutiveFailures++;
                            halted = halted || [problem.domain isEqualToString:NCLRResourceStorageErrorDomain] ||
                                ([problem.domain isEqualToString:NSURLErrorDomain] &&
                                 problem.code == NSURLErrorNotConnectedToInternet) ||
                                consecutiveFailures >= 12;
                        }
                        [state unlock];
                    }
                }];
            }
            [assetQueue waitUntilAllOperationsAreFinished];
        };

        reportAssets(started);
        downloadBatch(pending, concurrency);
        if (failures.count && !halted && !self.cancelRequested) {
            retrying = YES;
            reportAssets(NSProcessInfo.processInfo.systemUptime);
            downloadBatch(failures.allKeys, MIN(4, concurrency));
        }
        if (self.cancelRequested) { finish(@"下载已取消"); return; }
        if (done != sizes.count) {
            NSString *reason = lastFailure.localizedDescription ?: @"有资源未完成下载";
            finish([NSString stringWithFormat:@"已保存 %lu/%lu 个资源。%@。再次启动可继续下载。",
                    (unsigned long)done, (unsigned long)sizes.count, reason]);
            return;
        }
        NCLRLog(@"resource objects: BMCLAPI=%lu Mojang=%lu cache=%lu",
                (unsigned long)mirrorCount, (unsigned long)officialCount, (unsigned long)cachedCount);

        dispatch_sync(dispatch_get_main_queue(), ^{ self.cancellable = NO; });
        if (self.cancelRequested) { finish(@"下载已取消"); return; }

        // Every table is generated from the player's own client.jar, so the
        // app ships no Mojang-derived data.
        report(@"生成并组装游戏资源…", 0.92);
        NSString *destination = out;
        out = [out stringByAppendingString:@".preparing"];
        NSFileManager *files = NSFileManager.defaultManager;
        NSError *cleanupError = nil;
        if ([files fileExistsAtPath:out] && ![files removeItemAtPath:out error:&cleanupError]) {
            finish(cleanupError.localizedDescription);
            return;
        }
        NCLRCreateDirectory([out stringByDeletingLastPathComponent]);
        const char *message = horizon_ios_assemble_from_jar(jarPath.UTF8String,
                                                           indexPath.UTF8String,
                                                           objects.UTF8String,
                                                           out.UTF8String);
        if (message != NULL) {
            finish([NSString stringWithUTF8String:message]);
            return;
        }
        // hzr-device assembles models/data but not the optional 360 MB sound
        // store; copy the official sounds into the finished tree as well.
        report(@"复制原版音效…", 0.96);
        NSString *soundRoot = [out stringByAppendingPathComponent:@"assets/minecraft"];
        for (NSString *name in names) {
            NSString *dest = nil;
            if ([name isEqualToString:@"minecraft/sounds.json"]) {
                dest = [soundRoot stringByAppendingPathComponent:@"sounds.json"];
            } else if ([name hasPrefix:@"minecraft/sounds/"]) {
                dest = [soundRoot stringByAppendingPathComponent:
                        [name substringFromIndex:@"minecraft/".length]];
            } else {
                continue;
            }
            NCLRCreateDirectory([dest stringByDeletingLastPathComponent]);
            if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) continue;
            NSString *hash = objectsMap[name][@"hash"];
            NSString *source = [[objects stringByAppendingPathComponent:[hash substringToIndex:2]]
                                stringByAppendingPathComponent:hash];
            NSError *copyError = nil;
            if (![[NSFileManager defaultManager] copyItemAtPath:source toPath:dest error:&copyError]) {
                finish(copyError.localizedDescription);
                return;
            }
        }
        if (![[NSFileManager defaultManager] fileExistsAtPath:
                [out stringByAppendingPathComponent:@"horizon-resources.json"]]) {
            finish(@"组装完成但资源清单不存在");
            return;
        }
        if (![files fileExistsAtPath:[soundRoot stringByAppendingPathComponent:@"sounds.json"]] ||
            ![files fileExistsAtPath:[soundRoot stringByAppendingPathComponent:@"sounds"]]) {
            finish(@"原版音效资源缺失，无法完成安装");
            return;
        }
        NSError *publishError = nil;
        if ([files fileExistsAtPath:destination] &&
            ![files removeItemAtPath:destination error:&publishError]) {
            finish(publishError.localizedDescription);
            return;
        }
        if (![files moveItemAtPath:out toPath:destination error:&publishError]) {
            finish(publishError.localizedDescription);
            return;
        }
        finish(nil);
    });
}

@end

static CGFloat NCLRSmoothstep(CGFloat x) {
    x = MAX(0.0, MIN(1.0, x));
    return x * x * (3.0 - 2.0 * x);
}

static CIContext *NCLRTransitionCIContext(void) {
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        context = [CIContext contextWithOptions:@{
            kCIContextUseSoftwareRenderer : @NO,
        }];
    });
    return context;
}

@interface NCLRPageTransitionCoordinator : NSObject
@property (nonatomic, weak) UIView *containerView;
@property (nonatomic, strong) UIImageView *snapshotView;
@property (nonatomic, strong) UIImage *sourceImage;
@property (nonatomic, strong) CIImage *sourceCIImage;
@property (nonatomic, strong) CIContext *context;
@property (nonatomic, strong) CIFilter *clampFilter;
@property (nonatomic, strong) CIFilter *blurFilter;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) CFTimeInterval startedAt;
@property (nonatomic, assign) NSInteger direction;
@property (nonatomic, assign) BOOL active;
- (instancetype)initWithContainerView:(UIView *)containerView;
- (UIImage *)captureSnapshotFromView:(UIView *)rootView;
- (BOOL)installSnapshot:(UIImage *)image;
- (void)startBlur;
- (void)cancel;
- (void)updateSnapshotFrame;
@end

static UIWindow *NCLRIMEKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01 || !window.userInteractionEnabled) continue;
            if (window.isKeyWindow) return window;
            if (!fallback) fallback = window;
        }
    }
    return fallback;
}

// The shell owns the text-input responder while the game wants the keyboard.
// Winit's view only implements UIKeyInput, which cannot compose Chinese; a real
// UITextView can, and its committed text goes to the game as WindowEvent::Ime.
@interface NCLRTextInput : NSObject <UITextViewDelegate>
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, copy) NSString *lastText;
+ (instancetype)shared;
- (void)begin;
- (void)end;
@end

@implementation NCLRTextInput
+ (instancetype)shared {
    static NCLRTextInput *input;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ input = [[NCLRTextInput alloc] init]; });
    return input;
}

- (void)begin {
    UIWindow *window = NCLRIMEKeyWindow();
    if (!window) return;
    if (!self.textView) {
        UITextView *view = [[UITextView alloc] initWithFrame:
            CGRectMake(0.0, window.bounds.size.height - 1.0, 1.0, 1.0)];
        view.backgroundColor = UIColor.clearColor;
        view.tintColor = UIColor.clearColor;
        view.alpha = 0.02;
        view.keyboardType = UIKeyboardTypeDefault;
        view.autocorrectionType = UITextAutocorrectionTypeNo;
        view.autocapitalizationType = UITextAutocapitalizationTypeNone;
        view.spellCheckingType = UITextSpellCheckingTypeNo;
        view.delegate = self;
        self.textView = view;
    }
    self.textView.text = @"";
    self.lastText = @"";
    [window addSubview:self.textView];
    [self.textView becomeFirstResponder];
}

- (void)end {
    [self.textView resignFirstResponder];
    [self.textView removeFromSuperview];
    self.textView.text = @"";
    self.lastText = @"";
}

- (void)textViewDidChange:(UITextView *)textView {
    // While a Chinese keyboard composes, the text view holds marked (pinyin)
    // text; only the committed string is text the game should receive.
    if (textView.markedTextRange != nil) return;
    [self flushText:textView.text ?: @""];
}

- (void)flushText:(NSString *)text {
    NSString *previous = self.lastText ?: @"";
    if ([text isEqualToString:previous]) return;
    self.lastText = text;
    if (text.length > previous.length && [text hasPrefix:previous]) {
        [self commit:[text substringFromIndex:previous.length]];
        return;
    }
    if (text.length < previous.length && [previous hasPrefix:text]) {
        for (NSUInteger index = 0; index < previous.length - text.length; index++) {
            [self backspace];
        }
        return;
    }
    NSUInteger prefix = 0;
    NSUInteger limit = MIN(text.length, previous.length);
    while (prefix < limit && [text characterAtIndex:prefix] == [previous characterAtIndex:prefix]) {
        prefix++;
    }
    NSString *tail = [text substringFromIndex:prefix];
    if (tail.length > 0) {
        [self commit:tail];
    } else {
        [self backspace];
    }
}

- (BOOL)textView:(UITextView *)textView
    shouldChangeTextInRange:(NSRange)range
            replacementText:(NSString *)text {
    if ([text isEqualToString:@"\n"]) {
        horizon_ios_hardware_key(0x28, 1, 0, 0);
        horizon_ios_hardware_key(0x28, 0, 0, 0);
        return NO;
    }
    return YES;
}

- (void)commit:(NSString *)text {
    if (text.length == 0) return;
    horizon_ios_text_commit(text.UTF8String);
}

- (void)backspace {
    horizon_ios_hardware_key(0x2A, 1, 0, 0);
    horizon_ios_hardware_key(0x2A, 0, 0, 0);
}
@end

static void NCLRTextInputBeginHook(void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
        NCLRHardwareInput.shared.imeActive = YES;
        [NCLRHardwareInput.shared refreshPointerLock];
        [[NCLRTextInput shared] begin];
        // The keyboard's text view must get its own taps: drop the touch
        // overlay while the IME is up, restore it when the IME closes.
        [NCLRHardwareInput.shared setTouchOverlayEnabled:NO];
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

static void NCLRTextInputEndHook(void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
        [[NCLRTextInput shared] end];
        [NCLRHardwareInput.shared setTouchOverlayEnabled:YES];
        NCLRHardwareInput.shared.imeActive = NO;
        [NCLRHardwareInput.shared refreshPointerLock];
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
}


// Appearance and texture cache helpers used when preparing a launch.
static NSString *NCLRTextureCache(NSString *uuid, NSString *filename) {
    if (uuid.length != 32 ||
        [uuid rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdefABCDEF"] invertedSet]].location != NSNotFound) return nil;
    NSString *directory = NSTemporaryDirectory();
    return [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"nclr-%@-%@", uuid, filename]];
}

static NSDictionary *NCLRReadAppearance(NSString *uuid) {
    if (uuid.length == 0) return nil;
    NSData *data = [NSData dataWithContentsOfFile:[NCLRDocuments() stringByAppendingPathComponent:@".nclr-appearance.json"]];
    id profile = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [profile isKindOfClass:NSDictionary.class] && [profile[@"id"] isEqualToString:uuid] ? profile : nil;
}

static void NCLRSaveAppearance(NSDictionary *profile) {
    NSDictionary *appearance = @{
        @"id": profile[@"id"], @"skins": profile[@"skins"] ?: @[], @"capes": profile[@"capes"] ?: @[]
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:appearance options:0 error:nil];
    [data writeToFile:[NCLRDocuments() stringByAppendingPathComponent:@".nclr-appearance.json"] atomically:YES];
}

static NSDictionary *NCLRActiveTexture(NSDictionary *profile, NSString *key) {
    id values = profile[key];
    if (![values isKindOfClass:NSArray.class]) return nil;
    for (id entry in values) {
        if ([entry isKindOfClass:NSDictionary.class] && [entry[@"state"] isEqual:@"ACTIVE"]) return entry;
    }
    return nil;
}

static NSString *NCLRStoredOfflineTexturePath(NSString *path) {
    NSString *library = [[NCLRDocuments() stringByAppendingPathComponent:@"skins"] stringByAppendingString:@"/"];
    NSString *normalized = path.stringByStandardizingPath;
    return [normalized hasPrefix:library]
        ? [@"../skins/" stringByAppendingString:normalized.lastPathComponent] : path ?: @"";
}

static BOOL NCLRSaveOfflineProfile(NSDictionary *profile, NSString *skinPath, BOOL slim) {
    NSString *file = NCLRString(profile[@"file"]);
    if (file.length == 0) return NO;
    NSString *path = [NCLROfflineDirectory() stringByAppendingPathComponent:file];
    NSData *data = [NSData dataWithContentsOfFile:path];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSMutableDictionary *account = [json isKindOfClass:NSDictionary.class] ? [json mutableCopy]
        : [@{@"name": profile[@"name"], @"uuid": profile[@"uuid"]} mutableCopy];
    account[@"skin"] = NCLRStoredOfflineTexturePath(skinPath);
    if (profile[@"cape"]) account[@"cape"] = NCLRStoredOfflineTexturePath(NCLRString(profile[@"cape"]));
    account[@"slim"] = @(skinPath.length && slim);
    NSData *out = [NSJSONSerialization dataWithJSONObject:account options:NSJSONWritingPrettyPrinted error:nil];
    return out && [out writeToFile:path atomically:YES];
}
