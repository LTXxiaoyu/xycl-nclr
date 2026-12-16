#import <UIKit/UIKit.h>
#import "XYCLControls.h"
#import "xycontrols/XYCLControlsShim.m"
#import "xycontrols/DBNumberedSlider.m"
#import "xycontrols/customcontrols/NSPredicateUtilitiesExternal.m"
#import "xycontrols/customcontrols/ControlButton.m"
#import "xycontrols/customcontrols/ControlSubButton.m"
#import "xycontrols/customcontrols/ControlDrawer.m"
#import "xycontrols/customcontrols/ControlJoystick.m"
#import "xycontrols/customcontrols/ControlLayout.m"
#import "xycontrols/customcontrols/CustomControlsUtils.m"
#import "xycontrols/FileListViewController.m"
#import "xycontrols/CustomControlsViewController.m"
#import "xycontrols/CustomControlsViewController+UndoManager.m"

extern BOOL XYCLSuppressDialogs;

static NSString *XYCLControlsDocuments(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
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
    NSString *name = getPrefObject(@"control.default_ctrl");
    return XYCLControlsNormalizeFileName([name isKindOfClass:NSString.class] ? name : @"default.json");
}

NSString *XYCLControlsActiveLayoutPath(void) {
    NSString *directory = XYCLControlsDirectory();
    NSString *name = XYCLControlsCurrentFileName();
    NSString *path = [directory stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    NSString *defaultPath = [directory stringByAppendingPathComponent:@"default.json"];
    if (![NSFileManager.defaultManager fileExistsAtPath:defaultPath]) {
        NSString *bundled = XYCLControlsBundledDefaultLayoutPath();
        if (bundled.length) [NSFileManager.defaultManager copyItemAtPath:bundled toPath:defaultPath error:nil];
    }
    setPrefObject(@"control.default_ctrl", @"default.json");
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

static CGSize XYCLControlsScreenSize(void) {
    UIWindow *window = [UIWindow mainWindow];
    CGSize size = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;
    if (size.width <= 0 || size.height <= 0) size = UIScreen.mainScreen.bounds.size;
    if (size.width < size.height) return CGSizeMake(size.height, size.width);
    return size;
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

static void XYCLRecordGeometry(UIView *view, CGRect safe, CGSize screen, NSMutableDictionary *record) {
    CGRect frame = view.frame;
    CGFloat shorter = MIN(screen.width, screen.height);
    if (shorter <= 0) return;
    CGFloat centerX = safe.origin.x + CGRectGetMidX(frame);
    CGFloat centerY = safe.origin.y + CGRectGetMidY(frame);
    CGFloat width = frame.size.width / shorter;
    CGFloat height = frame.size.height / shorter;
    width = fmin(0.9, fmax(0.00001, width));
    height = fmin(0.9, fmax(0.00001, height));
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
    NSMutableDictionary *source = [NSJSONSerialization JSONObjectWithData:jsonData options:NSJSONReadingMutableContainers error:nil];
    if (![source isKindOfClass:NSMutableDictionary.class]) return nil;
    if (!source[@"version"] && !source[@"mControlDataList"] && !source[@"mJoystickDataList"]) return nil;
    CGSize screen = XYCLControlsScreenSize();
    CGRect safe = getSafeArea(CGRectMake(0, 0, screen.width, screen.height));
    ControlLayout *layoutView = [[ControlLayout alloc] initWithFrame:safe];
    XYCLSuppressDialogs = YES;
    [layoutView loadControlLayout:source];
    XYCLSuppressDialogs = NO;
    NSMutableArray *world = [NSMutableArray array];
    NSMutableSet *seenBuiltins = [NSMutableSet set];
    BOOL addedMove = NO;
    for (UIView *view in layoutView.subviews) {
        if ([view isKindOfClass:ControlJoystick.class]) {
            if (addedMove) continue;
            addedMove = YES;
            NSMutableDictionary *record = [@{@"id": @"move"} mutableCopy];
            XYCLRecordGeometry(view, safe, screen, record);
            [world addObject:record];
            continue;
        }
        if ([view isKindOfClass:ControlDrawer.class]) continue;
        if (![view isKindOfClass:ControlButton.class]) continue;
        ControlButton *button = (ControlButton *)view;
        NSDictionary *props = button.properties;
        if (![props isKindOfClass:NSDictionary.class]) continue;
        id displayInGame = props[@"displayInGame"];
        if ([displayInGame respondsToSelector:@selector(boolValue)] && ![displayInGame boolValue]) continue;
        if (button.frame.size.width < 2 || button.frame.size.height < 2) continue;
        NSMutableArray<NSNumber *> *codes = [NSMutableArray array];
        id keycodes = props[@"keycodes"];
        if ([keycodes isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)keycodes) {
                if ([item isKindOfClass:NSNumber.class] && [item integerValue] != 0) [codes addObject:item];
            }
        }
        if (codes.count == 0) continue;
        NSString *builtin = codes.count == 1 ? XYCLBuiltinControlForCode(codes.firstObject.integerValue) : nil;
        if (builtin.length) {
            if ([seenBuiltins containsObject:builtin]) continue;
            [seenBuiltins addObject:builtin];
            NSMutableDictionary *record = [@{@"id": builtin} mutableCopy];
            XYCLRecordGeometry(button, safe, screen, record);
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
        NSString *label = [props[@"name"] isKindOfClass:NSString.class] ? props[@"name"] : key;
        label = [label stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        if (!label.length) label = key;
        BOOL toggled = [props[@"isToggle"] respondsToSelector:@selector(boolValue)] ? [props[@"isToggle"] boolValue] : NO;
        BOOL swipe = [props[@"isSwipeable"] respondsToSelector:@selector(boolValue)] ? [props[@"isSwipeable"] boolValue] : NO;
        float opacity = [props[@"opacity"] respondsToSelector:@selector(floatValue)] ? [props[@"opacity"] floatValue] : 1.0f;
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
        XYCLRecordGeometry(button, safe, screen, record);
        [world addObject:record];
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
    setPrefObject(@"control.default_ctrl", @"default.json");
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
    setPrefObject(@"control.default_ctrl", @"imported.json");
    return XYCLControlsApplyLayoutDictionary(layout);
}

BOOL XYCLControlsExportActiveLayout(void) {
    XYCLControlsPrepareEnvironment();
    NSString *path = XYCLControlsActiveLayoutPath();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return NO;
    UIViewController *presenter = currentVC();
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

@interface XYCLControlsViewController : CustomControlsViewController
@end

@implementation XYCLControlsViewController

- (void)viewWillDisappear:(BOOL)animated {
    NSDictionary *layout = self.ctrlView.layoutDictionary;
    if ([layout isKindOfClass:NSDictionary.class] && !layout[@"NSErrorObject"] &&
        (layout[@"mControlDataList"] || layout[@"mJoystickDataList"])) {
        NSString *path = XYCLControlsActiveLayoutPath();
        NSData *data = [NSJSONSerialization dataWithJSONObject:layout options:NSJSONWritingPrettyPrinted error:nil];
        if (data.length) [data writeToFile:path options:NSDataWritingAtomic error:nil];
        XYCLControlsApplyLayoutDictionary(layout);
    }
    [super viewWillDisappear:animated];
}

@end

void XYCLControlsPresentEditor(UIViewController *presenter) {
    if (!presenter) return;
    XYCLControlsPrepareEnvironment();
    XYCLControlsViewController *editor = [[XYCLControlsViewController alloc] init];
    editor.getDefaultCtrl = ^NSString *{
        return XYCLControlsCurrentFileName();
    };
    editor.setDefaultCtrl = ^(NSString *name) {
        if (![name isKindOfClass:NSString.class] || !name.length) return;
        setPrefObject(@"control.default_ctrl", XYCLControlsNormalizeFileName(name));
    };
    editor.view.tintColor = UIColor.systemBlueColor;
    editor.modalPresentationStyle = UIModalPresentationFullScreen;
    [presenter presentViewController:editor animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
}
