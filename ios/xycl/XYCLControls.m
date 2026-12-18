#import <UIKit/UIKit.h>
#import "XYCLControls.h"
#import "NCLRLauncherPageContent.h"

static NSString *XYCLControlsDocuments(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject ?: @"";
}
static NSString *XYCLControlsDirectory(void) {
    return [XYCLControlsDocuments() stringByAppendingPathComponent:@"controlmap"];
}
static NSString *XYCLControlsNormalizeFileName(NSString *name) {
    NSString *base = [name lastPathComponent];
    if (!base.length) base = @"default";
    if ([base hasSuffix:@".json"]) base = [base stringByDeletingPathExtension];
    if (!base.length) base = @"default";
    return [base stringByAppendingString:@".json"];
}
static NSString *XYCLControlsBundledDefaultLayoutPath(void) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"default_controls" ofType:@"json"];
    if (path.length && [NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    return [XYCLControlsDocuments() stringByAppendingPathComponent:@"xyweb/default_controls.json"];
}
static NSString *XYCLControlsCurrentFileName(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:@"control.default_ctrl"];
    return XYCLControlsNormalizeFileName([value isKindOfClass:NSString.class] ? value : @"default.json");
}
static void XYCLControlsSetPref(NSString *key, id value) {
    id existing = [NSUserDefaults.standardUserDefaults objectForKey:key];
    if (value == nil) return;
    if ([value isKindOfClass:NSString.class] && [existing isKindOfClass:NSString.class] && [existing isEqual:value]) return;
    [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
}
static UIWindow *XYCLControlsKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive &&
            scene.activationState != UISceneActivationStateForegroundInactive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isHidden) return window;
        }
    }
    return nil;
}
static UIViewController *XYCLControlsTopViewController(void) {
    UIViewController *controller = XYCLControlsKeyWindow().rootViewController;
    while (controller.presentedViewController && !controller.presentedViewController.isBeingDismissed) {
        controller = controller.presentedViewController;
    }
    if ([controller isKindOfClass:UINavigationController.class]) {
        controller = ((UINavigationController *)controller).topViewController ?: controller;
    } else if ([controller isKindOfClass:UITabBarController.class]) {
        controller = ((UITabBarController *)controller).selectedViewController ?: controller;
    }
    return controller;
}
static CGSize XYCLControlsScreenSize(void) {
    UIWindow *window = XYCLControlsKeyWindow();
    CGSize size = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
    if (size.width <= 0 || size.height <= 0) size = UIScreen.mainScreen.bounds.size;
    if (size.width < size.height) return CGSizeMake(size.height, size.width);
    return size;
}
static CGRect XYCLControlsSafeArea(CGRect screen) {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults objectForKey:@"control.safe_area"];
    if ([saved isKindOfClass:NSDictionary.class]) {
        CGFloat sw = [saved[@"screenW"] doubleValue];
        CGFloat sh = [saved[@"screenH"] doubleValue];
        if (fabs(sw - screen.size.width) < 1.5 && fabs(sh - screen.size.height) < 1.5) {
            CGRect rect = CGRectMake([saved[@"x"] doubleValue], [saved[@"y"] doubleValue],
                                     [saved[@"w"] doubleValue], [saved[@"h"] doubleValue]);
            if (rect.size.width > 10 && rect.size.height > 10 && CGRectContainsRect(screen, rect)) return rect;
        }
    }
    UIWindow *window = XYCLControlsKeyWindow();
    if (window) return UIEdgeInsetsInsetRect(screen, window.safeAreaInsets);
    return screen;
}
NSString *XYCLControlsActiveLayoutPath(void) {
    NSString *directory = XYCLControlsDirectory();
    NSString *name = XYCLControlsCurrentFileName();
    NSString *path = [directory stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    NSString *defaultPath = [directory stringByAppendingPathComponent:@"default.json"];
    if (![NSFileManager.defaultManager fileExistsAtPath:defaultPath]) {
        NSString *bundled = XYCLControlsBundledDefaultLayoutPath();
        if (bundled.length && [NSFileManager.defaultManager fileExistsAtPath:bundled]) {
            [NSFileManager.defaultManager copyItemAtPath:bundled toPath:defaultPath error:nil];
        }
    }
    XYCLControlsSetPref(@"control.default_ctrl", @"default.json");
    return defaultPath;
}
void XYCLControlsPrepareEnvironment(void) {
    NSString *docs = XYCLControlsDocuments();
    setenv("AME_HOME", docs.UTF8String, 1);
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:XYCLControlsDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults objectForKey:@"control.button_scale"]) [defaults setObject:@100 forKey:@"control.button_scale"];
    if (![defaults objectForKey:@"control.default_ctrl"]) [defaults setObject:@"default.json" forKey:@"control.default_ctrl"];
    NSString *defaultPath = [XYCLControlsDirectory() stringByAppendingPathComponent:@"default.json"];
    if (![fm fileExistsAtPath:defaultPath]) {
        NSString *bundled = XYCLControlsBundledDefaultLayoutPath();
        if (bundled.length && [fm fileExistsAtPath:bundled]) [fm copyItemAtPath:bundled toPath:defaultPath error:nil];
    }
}
static NSString *XYCLKeyNameForCode(NSInteger code) {
    switch (code) {
        case -3: return @"mouseleft";
        case -4: return @"mouseright";
        case -6: return @"mousemiddle";
        case -1: return @"keyboard";
        default: break;
    }
    if (code >= 65 && code <= 90) return [[NSString stringWithFormat:@"%c", (char)code] lowercaseString];
    if (code >= 48 && code <= 57) return [NSString stringWithFormat:@"%ld", (long)(code - 48)];
    if (code >= 290 && code <= 314) return [NSString stringWithFormat:@"f%ld", (long)(code - 289)];
    if (code >= 320 && code <= 329) return [NSString stringWithFormat:@"keypad.%ld", (long)(code - 320)];
    switch (code) {
        case 256: return @"esc";
        case 257: return @"enter";
        case 258: return @"tab";
        case 259: return @"backspace";
        case 260: return @"insert";
        case 261: return @"delete";
        case 262: return @"arrowright";
        case 263: return @"arrowleft";
        case 264: return @"arrowdown";
        case 265: return @"arrowup";
        case 266: return @"page.up";
        case 267: return @"page.down";
        case 268: return @"home";
        case 269: return @"end";
        case 270: return @"print.screen";
        case 280: return @"caps.lock";
        case 281: return @"scroll.lock";
        case 282: return @"pause";
        case 32: return @"space";
        case 39: return @"apostrophe";
        case 44: return @"comma";
        case 45: return @"minus";
        case 46: return @"period";
        case 47: return @"slash";
        case 59: return @"semicolon";
        case 61: return @"equal";
        case 91: return @"left.bracket";
        case 92: return @"backslash";
        case 93: return @"right.bracket";
        case 96: return @"grave.accent";
        case 340: return @"left.shift";
        case 341: return @"left.control";
        case 342: return @"left.alt";
        case 343: return @"left.win";
        case 344: return @"right.shift";
        case 345: return @"right.control";
        case 346: return @"right.alt";
        case 347: return @"right.win";
        case 348: return @"menu";
        default: return nil;
    }
}
static NSString *XYCLBuiltinControlForCode(NSInteger code) {
    switch (code) {
        case 256: return @"pause";
        case -9: return @"pause";
        case 84: return @"chat";
        case 69: return @"inventory";
        case 32: return @"jump";
        case 340: return @"sneak";
        case -4: return @"use";
        case 341: return @"sprint";
        case -3: return @"attack";
        case -1: return @"keyboard";
        case -2: return @"settings";
        case 292: return @"debug";
        case 294: return @"perspective";
        case -6: return nil;
        default: return nil;
    }
}
static BOOL XYCLBoolean(id value) {
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}
static CGFloat XYCLNumber(id value, CGFloat fallback) {
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
}
static BOOL XYCLControlsEvaluate(NSString *expression, CGFloat w, CGFloat h, CGFloat savedScale,
                                 CGRect safe, CGFloat *outX, CGFloat *outY) {
    if (![expression isKindOfClass:NSString.class] || !expression.length) return NO;
    NSString *text = expression;
    NSDictionary *variables = @{
        @"top": @0, @"left": @0,
        @"right": @(safe.size.width - w), @"bottom": @(safe.size.height - h),
        @"width": @(w), @"height": @(h),
        @"screen_width": @(safe.size.width), @"screen_height": @(safe.size.height),
        @"margin": @2, @"preferred_scale": @(savedScale),
    };
    for (NSString *name in variables) {
        text = [text stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"${%@}", name]
                                               withString:[NSString stringWithFormat:@"%f", [variables[name] doubleValue]]];
    }
    text = [text stringByReplacingOccurrencesOfString:@"dp(" withString:@"(1.0 * "];
    text = [text stringByReplacingOccurrencesOfString:@"px(" withString:@"(1.0 * "];
    @try {
        NSExpression *compiled = [NSExpression expressionWithFormat:text];
        id value = [compiled expressionValueWithObject:@{@"pi": @(M_PI)} context:nil];
        if (![value isKindOfClass:NSNumber.class]) return NO;
        double result = [value doubleValue];
        if (!isfinite(result)) return NO;
        if (outX) *outX = result;
        if (outY) *outY = result;
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
static BOOL XYCLControlsFrameForItem(NSDictionary *item, CGFloat savedScale, CGFloat currentScale,
                                     CGRect safe, CGRect *outFrame) {
    if (![item isKindOfClass:NSDictionary.class]) return NO;
    CGFloat w = XYCLNumber(item[@"width"], 0);
    CGFloat h = XYCLNumber(item[@"height"], 0);
    if (w <= 0 || h <= 0) return NO;
    if (currentScale > 0 && savedScale != currentScale) {
        w *= savedScale / currentScale;
        h *= savedScale / currentScale;
    }
    CGFloat x = 0, y = 0;
    if (!XYCLControlsEvaluate(item[@"dynamicX"], w, h, savedScale, safe, &x, NULL)) return NO;
    if (!XYCLControlsEvaluate(item[@"dynamicY"], w, h, savedScale, safe, &y, NULL)) return NO;
    *outFrame = CGRectMake(safe.origin.x + x, safe.origin.y + y, w, h);
    return YES;
}
static void XYCLRecordGeometry(CGRect frame, CGRect safe, CGSize screen, NSMutableDictionary *record) {
    CGFloat shorter = MIN(screen.width, screen.height);
    if (shorter <= 0) return;
    CGFloat centerX = CGRectGetMidX(frame);
    CGFloat centerY = CGRectGetMidY(frame);
    CGFloat width = fmin(0.9, fmax(0.00001, frame.size.width / shorter));
    CGFloat height = fmin(0.9, fmax(0.00001, frame.size.height / shorter));
    record[@"x"] = @(fmin(1.0, fmax(0.0, centerX / screen.width)));
    record[@"y"] = @(fmin(1.0, fmax(0.0, centerY / screen.height)));
    record[@"width"] = @(width);
    record[@"height"] = @(height);
}
static NSArray *XYCLMenuEscapeRecords(void) {
    return @[
        @{@"id": @"escape", @"x": @0.958573, @"y": @0.073784, @"width": @0.088119, @"height": @0.090996}
    ];
}
static NSArray *XYCLChatRecords(void) {
    return @[
        @{@"id": @"custom-8cc7cd22-311f-44ee-b66c-71114804e68a", @"key": @"keyboard",
          @"label": @"键盘", @"background": @"native_so/keyboard.png", @"trigger": @"tap",
          @"x": @0.74, @"y": @0.15, @"width": @0.075, @"height": @0.075, @"opacity": @1.0},
        @{@"id": @"custom-1fbba535-a2c2-4ce0-95af-544c58258541", @"key": @"esc",
          @"label": @"退出聊天", @"background": @"native_so/esc.png", @"trigger": @"tap",
          @"x": @0.87, @"y": @0.15, @"width": @0.075, @"height": @0.075, @"opacity": @1.0}
    ];
}
static NSDictionary *XYCLControlsDictionaryFromLayout(NSDictionary *layout) {
    if (![layout isKindOfClass:NSDictionary.class]) return nil;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:layout options:0 error:nil];
    if (!jsonData) return nil;
    id decoded = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![decoded isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *source = decoded;
    id versionValue = source[@"version"];
    NSInteger version = [versionValue respondsToSelector:@selector(integerValue)] ? [versionValue integerValue] : 0;
    if (version != 8) {
        if (version == 0 && !source[@"mControlDataList"] && !source[@"mJoystickDataList"]) return nil;
        if (version != 0) return nil;
    }
    CGSize screen = XYCLControlsScreenSize();
    CGRect safe = XYCLControlsSafeArea(CGRectMake(0, 0, screen.width, screen.height));
    NSNumber *scaleValue = [NSUserDefaults.standardUserDefaults objectForKey:@"control.button_scale"];
    CGFloat savedScale = [scaleValue respondsToSelector:@selector(doubleValue)] && [scaleValue doubleValue] > 0 ? [scaleValue doubleValue] : 100.0;
    CGFloat currentScale = XYCLNumber(source[@"scaledAt"], savedScale);
    if (!(currentScale > 0)) currentScale = savedScale;
    NSMutableArray *world = [NSMutableArray array];
    NSMutableSet *seenBuiltins = [NSMutableSet set];
    NSArray *controls = [source[@"mControlDataList"] isKindOfClass:NSArray.class] ? source[@"mControlDataList"] : @[];
    for (NSDictionary *item in controls) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        id displayInGame = item[@"displayInGame"];
        if ([displayInGame respondsToSelector:@selector(boolValue)] && ![displayInGame boolValue]) continue;
        CGRect frame;
        if (!XYCLControlsFrameForItem(item, savedScale, currentScale, safe, &frame)) continue;
        if (frame.size.width < 2 || frame.size.height < 2) continue;
        NSMutableArray<NSNumber *> *codes = [NSMutableArray array];
        id keycodes = item[@"keycodes"];
        if ([keycodes isKindOfClass:NSArray.class]) {
            for (id entry in (NSArray *)keycodes) {
                if ([entry isKindOfClass:NSNumber.class] && [entry integerValue] != 0) [codes addObject:entry];
            }
        }
        if (codes.count == 0) continue;
        NSString *builtin = codes.count == 1 ? XYCLBuiltinControlForCode(codes.firstObject.integerValue) : nil;
        if (builtin.length) {
            if ([seenBuiltins containsObject:builtin]) continue;
            [seenBuiltins addObject:builtin];
            NSMutableDictionary *record = [@{@"id": builtin} mutableCopy];
            XYCLRecordGeometry(frame, safe, screen, record);
            [world addObject:record];
            continue;
        }
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (NSNumber *code in codes) {
            NSString *name = XYCLKeyNameForCode(code.integerValue);
            if (name.length && ![keys containsObject:name]) [keys addObject:name];
        }
        if (!keys.count) continue;
        NSString *key = keys.firstObject;
        NSString *label = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : key;
        label = [label stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        if (!label.length) label = key;
        BOOL toggled = XYCLBoolean(item[@"isToggle"]);
        BOOL swipe = XYCLBoolean(item[@"isSwipeable"]);
        float opacity = [item[@"opacity"] respondsToSelector:@selector(floatValue)] ? [item[@"opacity"] floatValue] : 1.0f;
        NSString *identifier = [@"custom-" stringByAppendingString:[[NSUUID UUID] UUIDString].lowercaseString];
        NSMutableDictionary *record = [@{
            @"id": identifier,
            @"key": key,
            @"label": label,
            @"trigger": toggled ? @"tap" : @"hold",
            @"swipe": @(swipe),
            @"opacity": @(fmin(1.0, fmax(0.15, opacity)))
        } mutableCopy];
        if (keys.count > 1) record[@"keys"] = keys;
        XYCLRecordGeometry(frame, safe, screen, record);
        [world addObject:record];
    }
    NSArray *joysticks = [source[@"mJoystickDataList"] isKindOfClass:NSArray.class] ? source[@"mJoystickDataList"] : @[];
    for (NSDictionary *item in joysticks) {
        CGRect frame;
        if (!XYCLControlsFrameForItem(item, savedScale, currentScale, safe, &frame)) continue;
        frame.size.height = frame.size.width;
        NSMutableDictionary *record = [@{@"id": @"move"} mutableCopy];
        XYCLRecordGeometry(frame, safe, screen, record);
        [world addObject:record];
        break;
    }
    return @{@"world": world};
}
BOOL XYCLControlsApplyLayoutDictionary(NSDictionary *layout) {
    NSDictionary *converted = XYCLControlsDictionaryFromLayout(layout);
    if (!converted) return NO;
    NSString *touchpadPath = [XYCLControlsDocuments() stringByAppendingPathComponent:@"touchpad.json"];
    NSMutableDictionary *profile = [NSMutableDictionary dictionary];
    NSData *existingData = [NSData dataWithContentsOfFile:touchpadPath];
    if (existingData) {
        id existing = [NSJSONSerialization JSONObjectWithData:existingData options:NSJSONReadingMutableContainers error:nil];
        if ([existing isKindOfClass:NSDictionary.class]) [profile addEntriesFromDictionary:existing];
    }
    profile[@"version"] = @1;
    profile[@"movement"] = @"joystick";
    profile[@"interaction"] = @"crosshair";
    if (!profile[@"sensitivity"]) profile[@"sensitivity"] = @1.0;
    NSMutableDictionary *layouts = [profile[@"layouts"] isKindOfClass:NSDictionary.class] ? [profile[@"layouts"] mutableCopy] : [NSMutableDictionary dictionary];
    layouts[@"world"] = converted[@"world"] ?: @[];
    if (![layouts[@"inventory"] isKindOfClass:NSArray.class]) layouts[@"inventory"] = XYCLMenuEscapeRecords();
    if (![layouts[@"pause"] isKindOfClass:NSArray.class]) layouts[@"pause"] = XYCLMenuEscapeRecords();
    if (![layouts[@"chat"] isKindOfClass:NSArray.class]) layouts[@"chat"] = XYCLChatRecords();
    profile[@"layouts"] = layouts;
    if (![profile[@"opacities"] isKindOfClass:NSDictionary.class]) {
        profile[@"opacities"] = @{@"world": @1.0, @"inventory": @1.0, @"pause": @1.0, @"chat": @1.0};
    }
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:profile options:NSJSONWritingPrettyPrinted error:&error];
    if (!data) return NO;
    if (![data writeToFile:touchpadPath options:NSDataWritingAtomic error:&error]) return NO;
    [NSUserDefaults.standardUserDefaults setObject:@"touchpad" forKey:@"NCLRTouchController"];
    [NSUserDefaults.standardUserDefaults synchronize];
    return YES;
}
BOOL XYCLControlsApplyActiveLayout(void) {
    XYCLControlsPrepareEnvironment();
    NSString *path = XYCLControlsActiveLayoutPath();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return NO;
    id layout = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![layout isKindOfClass:NSDictionary.class]) return NO;
    return XYCLControlsApplyLayoutDictionary(layout);
}
void XYCLControlsResetToDefault(void) {
    XYCLControlsPrepareEnvironment();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundled = XYCLControlsBundledDefaultLayoutPath();
    NSString *defaultPath = [XYCLControlsDirectory() stringByAppendingPathComponent:@"default.json"];
    if (bundled.length && [fm fileExistsAtPath:bundled]) {
        [fm removeItemAtPath:defaultPath error:nil];
        [fm copyItemAtPath:bundled toPath:defaultPath error:nil];
    }
    XYCLControlsSetPref(@"control.default_ctrl", @"default.json");
    XYCLControlsApplyActiveLayout();
}
BOOL XYCLControlsImportLayoutFromPath(NSString *path) {
    XYCLControlsPrepareEnvironment();
    if (![path isKindOfClass:NSString.class] || !path.length) return NO;
    NSString *resolved = path;
    if (![resolved isAbsolutePath]) resolved = [XYCLControlsDocuments() stringByAppendingPathComponent:resolved];
    if (![NSFileManager.defaultManager fileExistsAtPath:resolved]) {
        NSString *candidate = [XYCLControlsDirectory() stringByAppendingPathComponent:path.lastPathComponent];
        if ([NSFileManager.defaultManager fileExistsAtPath:candidate]) resolved = candidate;
    }
    NSData *data = [NSData dataWithContentsOfFile:resolved];
    if (!data) return NO;
    id layout = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![layout isKindOfClass:NSDictionary.class]) return NO;
    if (!XYCLControlsDictionaryFromLayout(layout)) return NO;
    NSString *importedPath = [XYCLControlsDirectory() stringByAppendingPathComponent:@"imported.json"];
    if (![data writeToFile:importedPath options:NSDataWritingAtomic error:nil]) return NO;
    XYCLControlsSetPref(@"control.default_ctrl", @"imported.json");
    return XYCLControlsApplyLayoutDictionary(layout);
}
BOOL XYCLControlsExportActiveLayout(void) {
    XYCLControlsPrepareEnvironment();
    NSString *path = XYCLControlsActiveLayoutPath();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return NO;
    UIViewController *presenter = XYCLControlsTopViewController();
    if (!presenter) return NO;
    NSURL *url = [NSURL fileURLWithPath:path];
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        activity.popoverPresentationController.sourceView = presenter.view;
        activity.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
        activity.popoverPresentationController.permittedArrowDirections = 0;
    }
    [presenter presentViewController:activity animated:YES completion:nil];
    return YES;
}
static NSString *XYCLControlsJSONString(id object) {
    if (!object || ![NSJSONSerialization isValidJSONObject:object]) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
static NSString *XYCLControlsErrorJSON(NSString *message) {
    NSString *json = XYCLControlsJSONString(@{@"ok": @NO, @"err": message ?: @"操作失败"});
    return json ?: @"{\"ok\":false,\"err\":\"操作失败\"}";
}
static NSArray<NSString *> *XYCLControlsLayoutNames(void) {
    NSArray *items = [NSFileManager.defaultManager contentsOfDirectoryAtPath:XYCLControlsDirectory() error:nil] ?: @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *item in items) {
        if ([item.pathExtension.lowercaseString isEqualToString:@"json"]) [names addObject:item];
    }
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    return names;
}
static NSDictionary *XYCLControlsReadLayoutNamed(NSString *rawName) {
    XYCLControlsPrepareEnvironment();
    NSString *name = rawName.length ? XYCLControlsNormalizeFileName(rawName) : XYCLControlsCurrentFileName();
    NSString *path = [XYCLControlsDirectory() stringByAppendingPathComponent:name];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:path] && (!rawName.length || [name isEqualToString:@"default.json"])) {
        NSString *bundled = XYCLControlsBundledDefaultLayoutPath();
        if (bundled.length && [fm fileExistsAtPath:bundled]) [fm copyItemAtPath:bundled toPath:path error:nil];
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}
NSString *XYCLControlsStateJSON(NSString * _Nullable layoutName) {
    XYCLControlsPrepareEnvironment();
    NSString *name = layoutName.length ? XYCLControlsNormalizeFileName(layoutName) : XYCLControlsCurrentFileName();
    NSDictionary *layout = XYCLControlsReadLayoutNamed(name);
    if (!layout) return XYCLControlsErrorJSON(@"找不到键位布局");
    NSInteger version = [layout[@"version"] respondsToSelector:@selector(integerValue)] ? [layout[@"version"] integerValue] : 0;
    if (version != 8) return XYCLControlsErrorJSON(@"不支持的键位布局版本");
    CGSize screen = XYCLControlsScreenSize();
    CGRect safe = XYCLControlsSafeArea(CGRectMake(0, 0, screen.width, screen.height));
    NSNumber *scaleValue = [NSUserDefaults.standardUserDefaults objectForKey:@"control.button_scale"];
    CGFloat savedScale = [scaleValue respondsToSelector:@selector(doubleValue)] && [scaleValue doubleValue] > 0 ? [scaleValue doubleValue] : 100.0;
    CGFloat currentScale = XYCLNumber(layout[@"scaledAt"], savedScale);
    if (!(currentScale > 0)) currentScale = savedScale;
    NSMutableArray *controls = [NSMutableArray array];
    NSArray *source = [layout[@"mControlDataList"] isKindOfClass:NSArray.class] ? layout[@"mControlDataList"] : @[];
    for (NSUInteger index = 0; index < source.count; index++) {
        NSDictionary *item = source[index];
        if (![item isKindOfClass:NSDictionary.class]) continue;
        id displayInGame = item[@"displayInGame"];
        if ([displayInGame respondsToSelector:@selector(boolValue)] && ![displayInGame boolValue]) continue;
        CGRect frame;
        if (!XYCLControlsFrameForItem(item, savedScale, currentScale, safe, &frame)) continue;
        if (frame.size.width < 2 || frame.size.height < 2) continue;
        NSMutableArray *codes = [NSMutableArray array];
        id keycodes = item[@"keycodes"];
        if ([keycodes isKindOfClass:NSArray.class]) {
            for (id entry in (NSArray *)keycodes) {
                if (codes.count >= 4) break;
                [codes addObject:[entry isKindOfClass:NSNumber.class] ? @([entry integerValue]) : @0];
            }
        }
        while (codes.count < 4) [codes addObject:@0];
        NSMutableDictionary *record = [NSMutableDictionary dictionary];
        XYCLRecordGeometry(frame, safe, screen, record);
        record[@"i"] = @(index);
        record[@"name"] = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : @"";
        record[@"keys"] = codes;
        record[@"toggle"] = @(XYCLBoolean(item[@"isToggle"]));
        record[@"swipe"] = @(XYCLBoolean(item[@"isSwipeable"]));
        float opacity = [item[@"opacity"] respondsToSelector:@selector(floatValue)] ? [item[@"opacity"] floatValue] : 1.0f;
        record[@"opacity"] = @(fmin(1.0, fmax(0.15, opacity)));
        [controls addObject:record];
    }
    NSMutableArray *joysticks = [NSMutableArray array];
    NSArray *joystickSource = [layout[@"mJoystickDataList"] isKindOfClass:NSArray.class] ? layout[@"mJoystickDataList"] : @[];
    for (NSUInteger index = 0; index < joystickSource.count; index++) {
        NSDictionary *item = joystickSource[index];
        if (![item isKindOfClass:NSDictionary.class]) continue;
        CGRect frame;
        if (!XYCLControlsFrameForItem(item, savedScale, currentScale, safe, &frame)) continue;
        frame.size.height = frame.size.width;
        NSMutableDictionary *record = [NSMutableDictionary dictionary];
        XYCLRecordGeometry(frame, safe, screen, record);
        record[@"i"] = @(index);
        record[@"name"] = [item[@"name"] isKindOfClass:NSString.class] && [item[@"name"] length] ? item[@"name"] : @"移动";
        [joysticks addObject:record];
    }
    NSDictionary *payload = @{
        @"ok": @YES, @"name": name, @"current": XYCLControlsCurrentFileName(),
        @"layouts": XYCLControlsLayoutNames(), @"scaledAt": @(savedScale),
        @"screen": @{@"w": @(screen.width), @"h": @(screen.height), @"safeX": @(safe.origin.x), @"safeY": @(safe.origin.y), @"safeW": @(safe.size.width), @"safeH": @(safe.size.height)},
        @"controls": controls, @"joysticks": joysticks
    };
    return XYCLControlsJSONString(payload) ?: XYCLControlsErrorJSON(@"键位布局序列化失败");
}
static NSDictionary *XYCLControlsGeometryForNormalized(CGFloat nx, CGFloat ny, CGFloat nw, CGFloat nh, CGSize screen, CGRect safe, CGFloat shorter, BOOL square) {
    nw = fmin(0.9, fmax(0.00001, nw));
    nh = fmin(0.9, fmax(0.00001, nh));
    if (square) nh = nw;
    CGFloat W = nw * shorter, H = nh * shorter;
    CGFloat centerX = fmin(1.0, fmax(0.0, nx)) * screen.width;
    CGFloat centerY = fmin(1.0, fmax(0.0, ny)) * screen.height;
    CGFloat fx = 0;
    if (safe.size.width - W > 0.5) {
        CGFloat left = centerX - safe.origin.x - W / 2;
        fx = fmin(1.0, fmax(0.0, left / (safe.size.width - W)));
    }
    CGFloat fy = 0;
    if (safe.size.height - H > 0.5) {
        CGFloat top = centerY - safe.origin.y - H / 2;
        fy = fmin(1.0, fmax(0.0, top / (safe.size.height - H)));
    }
    return @{@"width": @(W), @"height": @(H),
             @"dynamicX": [NSString stringWithFormat:@"(${screen_width} - ${width}) * %.8f", fx],
             @"dynamicY": [NSString stringWithFormat:@"(${screen_height} - ${height}) * %.8f", fy]};
}
NSString *XYCLControlsSaveLayoutPayload(NSString *payload) {
    XYCLControlsPrepareEnvironment();
    if (![payload isKindOfClass:NSString.class] || !payload.length) return XYCLControlsErrorJSON(@"保存数据为空");
    NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
    id decoded = payloadData ? [NSJSONSerialization JSONObjectWithData:payloadData options:0 error:nil] : nil;
    if (![decoded isKindOfClass:NSDictionary.class]) return XYCLControlsErrorJSON(@"保存数据格式错误");
    NSDictionary *request = decoded;
    NSString *baseRaw = [request[@"base"] isKindOfClass:NSString.class] ? [request[@"base"] lastPathComponent] : @"";
    NSString *targetRaw = [request[@"name"] isKindOfClass:NSString.class] ? request[@"name"] : @"";
    NSString *target = XYCLControlsNormalizeFileName(targetRaw.length ? targetRaw : (baseRaw.length ? baseRaw : XYCLControlsCurrentFileName()));
    NSDictionary *baseLayout = XYCLControlsReadLayoutNamed(baseRaw.length ? baseRaw : nil);
    if (!baseLayout) baseLayout = XYCLControlsReadLayoutNamed(@"default.json");
    if (!baseLayout) return XYCLControlsErrorJSON(@"找不到基础键位布局");
    NSInteger version = [baseLayout[@"version"] respondsToSelector:@selector(integerValue)] ? [baseLayout[@"version"] integerValue] : 0;
    if (version != 8) return XYCLControlsErrorJSON(@"不支持的键位布局版本");
    NSData *baseData = [NSJSONSerialization dataWithJSONObject:baseLayout options:0 error:nil];
    id mutableObject = baseData ? [NSJSONSerialization JSONObjectWithData:baseData options:NSJSONReadingMutableContainers error:nil] : nil;
    if (![mutableObject isKindOfClass:NSMutableDictionary.class]) return XYCLControlsErrorJSON(@"键位布局复制失败");
    NSMutableDictionary *layout = mutableObject;
    NSMutableArray *items = [layout[@"mControlDataList"] isKindOfClass:NSArray.class] ? [layout[@"mControlDataList"] mutableCopy] : [NSMutableArray array];
    NSMutableArray *joysticks = [layout[@"mJoystickDataList"] isKindOfClass:NSArray.class] ? [layout[@"mJoystickDataList"] mutableCopy] : [NSMutableArray array];
    CGSize screen = XYCLControlsScreenSize();
    CGRect safe = XYCLControlsSafeArea(CGRectMake(0, 0, screen.width, screen.height));
    CGFloat shorter = MIN(screen.width, screen.height);
    if (shorter <= 0) return XYCLControlsErrorJSON(@"无法获取屏幕尺寸");
    NSNumber *scaleValue = [NSUserDefaults.standardUserDefaults objectForKey:@"control.button_scale"];
    CGFloat savedScale = [scaleValue respondsToSelector:@selector(doubleValue)] && [scaleValue doubleValue] > 0 ? [scaleValue doubleValue] : 100.0;
    NSArray *controls = [request[@"controls"] isKindOfClass:NSArray.class] ? request[@"controls"] : @[];
    for (NSDictionary *record in controls) {
        if (![record isKindOfClass:NSDictionary.class]) continue;
        NSInteger index = [record[@"i"] respondsToSelector:@selector(integerValue)] ? [record[@"i"] integerValue] : -1;
        NSMutableDictionary *item = nil;
        if (index >= 0 && (NSUInteger)index < items.count && [items[index] isKindOfClass:NSDictionary.class]) {
            item = [items[index] mutableCopy];
            items[index] = item;
        }
        if (!item) {
            item = [@{@"name": @"按键", @"keycodes": @[@0, @0, @0, @0], @"dynamicX": @"0", @"dynamicY": @"0",
                      @"width": @40, @"height": @40, @"isToggle": @NO, @"isSwipeable": @NO, @"opacity": @1.0,
                      @"displayInGame": @YES, @"displayInMenu": @YES} mutableCopy];
            [items addObject:item];
        }
        NSMutableArray *keycodes = [NSMutableArray array];
        id keys = record[@"keys"];
        if ([keys isKindOfClass:NSArray.class]) {
            for (id entry in (NSArray *)keys) {
                if (keycodes.count >= 4) break;
                [keycodes addObject:@([entry isKindOfClass:NSNumber.class] ? [entry integerValue] : 0)];
            }
        }
        while (keycodes.count < 4) [keycodes addObject:@0];
        item[@"keycodes"] = keycodes;
        item[@"name"] = [record[@"name"] isKindOfClass:NSString.class] ? record[@"name"] : @"";
        item[@"isToggle"] = @([record[@"toggle"] respondsToSelector:@selector(boolValue)] && [record[@"toggle"] boolValue]);
        item[@"isSwipeable"] = @([record[@"swipe"] respondsToSelector:@selector(boolValue)] && [record[@"swipe"] boolValue]);
        float opacity = [record[@"opacity"] respondsToSelector:@selector(floatValue)] ? [record[@"opacity"] floatValue] : 1.0f;
        item[@"opacity"] = @(fmin(1.0, fmax(0.15, opacity)));
        item[@"displayInGame"] = @YES;
        if (!item[@"displayInMenu"]) item[@"displayInMenu"] = @YES;
        NSDictionary *geometry = XYCLControlsGeometryForNormalized(XYCLNumber(record[@"x"], 0.5), XYCLNumber(record[@"y"], 0.5), XYCLNumber(record[@"w"], 0.07), XYCLNumber(record[@"h"], 0.07), screen, safe, shorter, NO);
        [item addEntriesFromDictionary:geometry];
    }
    NSArray *joystickRecords = [request[@"joysticks"] isKindOfClass:NSArray.class] ? request[@"joysticks"] : @[];
    for (NSDictionary *record in joystickRecords) {
        if (![record isKindOfClass:NSDictionary.class]) continue;
        NSInteger index = [record[@"i"] respondsToSelector:@selector(integerValue)] ? [record[@"i"] integerValue] : -1;
        NSMutableDictionary *item = nil;
        if (index >= 0 && (NSUInteger)index < joysticks.count && [joysticks[index] isKindOfClass:NSDictionary.class]) {
            item = [joysticks[index] mutableCopy];
            joysticks[index] = item;
        }
        if (!item) {
            item = [@{@"name": @"移动", @"width": @160, @"height": @160, @"dynamicX": @"0", @"dynamicY": @"0"} mutableCopy];
            [joysticks addObject:item];
        }
        if ([record[@"name"] isKindOfClass:NSString.class] && [record[@"name"] length]) item[@"name"] = record[@"name"];
        if (![item[@"name"] isKindOfClass:NSString.class] || ![item[@"name"] length]) item[@"name"] = @"移动";
        NSDictionary *geometry = XYCLControlsGeometryForNormalized(XYCLNumber(record[@"x"], 0.2), XYCLNumber(record[@"y"], 0.75), XYCLNumber(record[@"w"], 0.16), XYCLNumber(record[@"w"], 0.16), screen, safe, shorter, YES);
        [item addEntriesFromDictionary:geometry];
    }
    NSArray *deleted = [request[@"deleted"] isKindOfClass:NSArray.class] ? request[@"deleted"] : @[];
    NSMutableIndexSet *deleteIndexes = [NSMutableIndexSet indexSet];
    for (id entry in deleted) {
        if (![entry isKindOfClass:NSNumber.class]) continue;
        NSInteger index = [entry integerValue];
        if (index >= 0 && (NSUInteger)index < items.count) [deleteIndexes addIndex:(NSUInteger)index];
    }
    if (deleteIndexes.count) [items removeObjectsAtIndexes:deleteIndexes];
    NSArray *deletedJoysticks = [request[@"deletedJoysticks"] isKindOfClass:NSArray.class] ? request[@"deletedJoysticks"] : @[];
    NSMutableIndexSet *deleteJoystickIndexes = [NSMutableIndexSet indexSet];
    for (id entry in deletedJoysticks) {
        if (![entry isKindOfClass:NSNumber.class]) continue;
        NSInteger index = [entry integerValue];
        if (index >= 0 && (NSUInteger)index < joysticks.count) [deleteJoystickIndexes addIndex:(NSUInteger)index];
    }
    if (deleteJoystickIndexes.count) [joysticks removeObjectsAtIndexes:deleteJoystickIndexes];
    layout[@"version"] = @8;
    layout[@"scaledAt"] = @(savedScale);
    layout[@"mControlDataList"] = items;
    layout[@"mJoystickDataList"] = joysticks;
    NSData *outData = [NSJSONSerialization dataWithJSONObject:layout options:NSJSONWritingPrettyPrinted error:nil];
    if (!outData) return XYCLControlsErrorJSON(@"键位布局生成失败");
    NSString *outPath = [XYCLControlsDirectory() stringByAppendingPathComponent:target];
    if (![outData writeToFile:outPath options:NSDataWritingAtomic error:nil]) return XYCLControlsErrorJSON(@"保存文件失败");
    XYCLControlsSetPref(@"control.default_ctrl", target);
    if (!XYCLControlsApplyActiveLayout()) return XYCLControlsErrorJSON(@"保存成功，但应用键位布局失败");
    return XYCLControlsStateJSON(target);
}
NSString *XYCLControlsSelectLayout(NSString *name) {
    XYCLControlsPrepareEnvironment();
    if (![name isKindOfClass:NSString.class] || !name.length) return XYCLControlsErrorJSON(@"缺少布局名称");
    NSString *target = XYCLControlsNormalizeFileName(name);
    NSString *path = [XYCLControlsDirectory() stringByAppendingPathComponent:target];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return XYCLControlsErrorJSON(@"找不到这个键位布局");
    if (!XYCLControlsReadLayoutNamed(target)) return XYCLControlsErrorJSON(@"键位布局无法读取");
    NSString *previous = XYCLControlsCurrentFileName();
    XYCLControlsSetPref(@"control.default_ctrl", target);
    if (!XYCLControlsApplyActiveLayout()) {
        XYCLControlsSetPref(@"control.default_ctrl", previous);
        return XYCLControlsErrorJSON(@"应用键位布局失败");
    }
    return XYCLControlsStateJSON(target);
}
NSString *XYCLControlsDeleteLayout(NSString *name) {
    XYCLControlsPrepareEnvironment();
    if (![name isKindOfClass:NSString.class] || !name.length) return XYCLControlsErrorJSON(@"缺少布局名称");
    NSString *target = XYCLControlsNormalizeFileName(name);
    if ([target isEqualToString:@"default.json"]) return XYCLControlsErrorJSON(@"默认布局不能删除");
    NSString *path = [XYCLControlsDirectory() stringByAppendingPathComponent:target];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return XYCLControlsErrorJSON(@"找不到这个键位布局");
    NSError *error = nil;
    if (![NSFileManager.defaultManager removeItemAtPath:path error:&error]) {
        return XYCLControlsErrorJSON([NSString stringWithFormat:@"删除失败：%@", error.localizedDescription ?: @"未知错误"]);
    }
    if ([XYCLControlsCurrentFileName() isEqualToString:target]) {
        XYCLControlsSetPref(@"control.default_ctrl", @"default.json");
        XYCLControlsApplyActiveLayout();
    }
    return XYCLControlsJSONString(@{@"ok": @YES}) ?: XYCLControlsErrorJSON(@"删除失败");
}

void XYCLControlsPresentEditor(UIViewController *presenter) {
    (void)presenter;
}

// The engine's touchpad editor still references this toolbar class from Swift.
// The self-built launcher does not present that editor in this phase.
@implementation NCLRLauncherModalToolbar
- (instancetype)initWithTitle:(NSString *)title
                      content:(UIView *)content
                      palette:(NCLRAccountPalette *)palette
                  cancelTitle:(NSString *)cancelTitle
                 confirmTitle:(NSString *)confirmTitle
            confirmIdentifier:(NSString *)confirmIdentifier
                       cancel:(dispatch_block_t)cancel
                      confirm:(dispatch_block_t)confirm {
    return [super init];
}
- (void)attachTo:(UIViewController *)parent {}
- (void)updateConfirmVisible:(BOOL)visible enabled:(BOOL)enabled {}
@end
