#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "utils.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "UIKit+hook.h"

BOOL debugLogEnabled = NO;
BOOL isJailbroken = NO;
BOOL isControlModifiable = NO;
BOOL isGrabbing = NO;
BOOL leftShiftHeld = NO;
CGFloat lastXValue = 0;
CGFloat lastYValue = 0;
UIViewController* tmpRootVC = nil;
BOOL XYCLSuppressDialogs = NO;

@implementation UIWindow (global)
+ (UIWindow *)mainWindow {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
            if (!fallback) fallback = window;
        }
    }
    if (!fallback) fallback = UIApplication.sharedApplication.windows.firstObject;
    return fallback;
}
+ (UIWindow *)externalWindow { return nil; }
@end

static UIWindow *XYCLShimKeyWindow(void) {
    UIWindow *window = [UIWindow mainWindow];
    if (!window) window = UIApplication.sharedApplication.windows.firstObject;
    return window;
}

UIViewController* currentVC(void) {
    UIViewController *controller = XYCLShimKeyWindow().rootViewController;
    if (!controller) controller = tmpRootVC;
    while (controller.presentedViewController) controller = controller.presentedViewController;
    return controller;
}

void openLink(UIViewController* sender, NSURL* link) {
    if (!link) return;
    [UIApplication.sharedApplication openURL:link options:@{} completionHandler:nil];
}

void handle_fatal_exit(int code) {
    NSLog(@"XYCL fatal exit: %d", code);
}

NSString* localize(NSString* key, NSString* comment) {
    static NSDictionary *zh = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        zh = @{
            @"custom_controls.hint": @"长按空白处添加按钮；点按按钮编辑；拖动移动；长按按钮修改键位。",
            @"custom_controls.control_menu.exit": @"退出",
            @"custom_controls.control_menu.save": @"保存键位",
            @"custom_controls.control_menu.load": @"加载键位",
            @"custom_controls.control_menu.safe_area": @"安全区",
            @"custom_controls.control_menu.add_button": @"添加按钮",
            @"custom_controls.control_menu.add_drawer": @"添加抽屉",
            @"custom_controls.control_menu.add_joystick": @"添加摇杆",
            @"custom_controls.control_menu.exit.warn": @"是否保存更改？",
            @"custom_controls.control_menu.discard_changes": @"放弃更改",
            @"custom_controls.control_menu.save.error.json": @"保存失败：JSON 序列化错误",
            @"custom_controls.control_menu.save.error.write": @"保存失败：写入出错",
            @"custom_controls.button_menu.add_subbutton": @"添加子按钮",
            @"custom_controls.button_edit.name": @"名称",
            @"custom_controls.button_edit.size": @"尺寸",
            @"custom_controls.button_edit.orientation": @"方向",
            @"custom_controls.button_edit.forward_lock": @"摇杆前推锁定",
            @"custom_controls.button_edit.mapping": @"按键映射",
            @"custom_controls.button_edit.toggleable": @"可切换（点按切换）",
            @"custom_controls.button_edit.mouse_pass": @"鼠标穿透",
            @"custom_controls.button_edit.swipeable": @"可滑动",
            @"custom_controls.button_edit.bg_color": @"背景颜色",
            @"custom_controls.button_edit.stroke_width": @"边框宽度",
            @"custom_controls.button_edit.stroke_color": @"边框颜色",
            @"custom_controls.button_edit.corner_radius": @"圆角半径",
            @"custom_controls.button_edit.opacity": @"不透明度",
            @"custom_controls.button_edit.visibility": @"显示位置",
            @"Always": @"始终显示",
            @"custom_controls.error.incompatible": @"不兼容的键位版本 %d",
            @"Edit": @"编辑",
            @"Copy": @"复制",
            @"Remove": @"删除",
            @"Move": @"移动",
            @"Resize": @"调整大小",
            @"Error": @"错误",
            @"OK": @"确定",
            @"Cancel": @"取消",
            @"Name": @"名称"
        };
    });
    NSString *value = zh[key];
    if (value) return value;
    if ([key hasPrefix:@"custom_controls."]) return [key stringByReplacingOccurrencesOfString:@"custom_controls." withString:@""];
    return key ?: @"";
}

NSMutableDictionary* parseJSONFromFile(NSString *path) {
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
    if (!data) {
        if (!error) error = [NSError errorWithDomain:@"XYCLControls" code:2 userInfo:@{NSLocalizedDescriptionKey: @"File not found"}];
        return [@{@"NSErrorObject": error} mutableCopy];
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
    if (![parsed isKindOfClass:NSMutableDictionary.class]) {
        if (!error) error = [NSError errorWithDomain:@"XYCLControls" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Invalid layout JSON"}];
        return [@{@"NSErrorObject": error} mutableCopy];
    }
    return parsed;
}

NSError* saveJSONToFile(NSDictionary *dict, NSString *path) {
    if (!dict) return [NSError errorWithDomain:@"XYCLControls" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Nothing to save"}];
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&error];
    if (!data) return error;
    NSString *directory = [path stringByDeletingLastPathComponent];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) return error;
    return nil;
}

id getPrefObject(NSString *key) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:key];
    if (value) return value;
    if ([key isEqualToString:@"control.button_scale"]) return @100;
    if ([key isEqualToString:@"control.default_ctrl"]) return @"default.json";
    return nil;
}
BOOL getPrefBool(NSString *key) { id value = getPrefObject(key); return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO; }
float getPrefFloat(NSString *key) { id value = getPrefObject(key); return [value respondsToSelector:@selector(floatValue)] ? [value floatValue] : 0.0f; }
NSInteger getPrefInt(NSString *key) { id value = getPrefObject(key); return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0; }
void setPrefObject(NSString *key, id value) { if (key.length) [NSUserDefaults.standardUserDefaults setObject:value forKey:key]; }
void setPrefBool(NSString *key, BOOL value) { setPrefObject(key, @(value)); }
void setPrefFloat(NSString *key, float value) { setPrefObject(key, @(value)); }
void setPrefInt(NSString *key, NSInteger value) { setPrefObject(key, @(value)); }

void loadPreferences(BOOL reset) { (void)reset; }
void toggleIsolatedPref(BOOL forceEnable) { (void)forceEnable; }
void resetWarnings(void) { (void)0; }
BOOL getEntitlementValue(NSString *key) { (void)key; return NO; }
NSString* getSelectedJavaHome(NSString* defaultJRETag, int minVersion) { (void)defaultJRETag; (void)minVersion; return nil; }
NSArray* getRendererKeys(BOOL containsDefault) { (void)containsDefault; return @[]; }
NSArray* getRendererNames(BOOL containsDefault) { (void)containsDefault; return @[]; }

UIEdgeInsets getDefaultSafeArea(void) {
    UIWindow *window = XYCLShimKeyWindow();
    if (window) return window.safeAreaInsets;
    return UIEdgeInsetsZero;
}

CGRect getSafeArea(CGRect screenBounds) {
    NSDictionary *saved = getPrefObject(@"control.safe_area");
    if ([saved isKindOfClass:NSDictionary.class]) {
        CGFloat sw = [saved[@"screenW"] doubleValue];
        CGFloat sh = [saved[@"screenH"] doubleValue];
        if (fabs(sw - screenBounds.size.width) < 1.5 && fabs(sh - screenBounds.size.height) < 1.5) {
            CGRect rect = CGRectMake([saved[@"x"] doubleValue], [saved[@"y"] doubleValue],
                                     [saved[@"w"] doubleValue], [saved[@"h"] doubleValue]);
            if (rect.size.width > 10 && rect.size.height > 10 && CGRectContainsRect(screenBounds, rect)) return rect;
        }
    }
    return UIEdgeInsetsInsetRect(screenBounds, getDefaultSafeArea());
}

void setSafeArea(CGSize screenSize, CGRect safeArea) {
    NSDictionary *stored = @{@"screenW": @(screenSize.width), @"screenH": @(screenSize.height),
                             @"x": @(safeArea.origin.x), @"y": @(safeArea.origin.y),
                             @"w": @(safeArea.size.width), @"h": @(safeArea.size.height)};
    setPrefObject(@"control.safe_area", stored);
}

void customNSLog(const char *file, int lineNumber, const char *functionName, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[XYCLControls] %@", message);
}

CGFloat MathUtils_dist(CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2) { return hypot(x2 - x1, y2 - y1); }
CGFloat MathUtils_map(CGFloat x, CGFloat in_min, CGFloat in_max, CGFloat out_min, CGFloat out_max) {
    if (in_max == in_min) return out_min;
    return (x - in_min) * (out_max - out_min) / (in_max - in_min) + out_min;
}
CGFloat dpToPx(CGFloat dp) { return dp * UIScreen.mainScreen.scale; }
CGFloat pxToDp(CGFloat px) { return px / UIScreen.mainScreen.scale; }
void setButtonPointerInteraction(UIButton *button) { (void)button; }
void CallbackBridge_nativeSendKey(int key, int scancode, int action, int mods) { (void)key; (void)scancode; (void)action; (void)mods; }
void CallbackBridge_nativeSendMouseButton(int button, int action, int mods) { (void)button; (void)action; (void)mods; }

void showDialog(NSString* title, NSString* message) {
    if (XYCLSuppressDialogs) return;
    void (^present)(void) = ^{
        UIViewController *presenter = currentVC();
        if (!presenter || !presenter.view.window) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title ?: @"" message:message ?: @"" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    };
    if (NSThread.isMainThread) present(); else dispatch_async(dispatch_get_main_queue(), present);
}
