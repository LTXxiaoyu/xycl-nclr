#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

@interface XYCLLaunchBackgroundView : UIView
@end

@implementation XYCLLaunchBackgroundView
+ (Class)layerClass {
    return CAGradientLayer.class;
}
@end

@interface XYCLLaunchOverlay : NSObject
+ (void)beginInScene:(UIWindowScene *)scene gameVersion:(NSString *)version;
+ (void)end;
@end

@interface XYCLLaunchOverlay ()
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *logPath;
@property (nonatomic, copy) NSString *lastText;
@property (nonatomic, copy) NSString *appVersion;
@property (nonatomic, copy) NSString *gameVersion;
@property (nonatomic, assign) CFAbsoluteTime startedAt;
@property (nonatomic, assign) CFAbsoluteTime firstFrameAt;
@property (nonatomic, assign) BOOL ending;
@end

static XYCLLaunchOverlay *XYCLCurrentOverlay = nil;

@implementation XYCLLaunchOverlay

+ (void)beginInScene:(UIWindowScene *)scene gameVersion:(NSString *)version {
    if (!scene) return;
    if (XYCLCurrentOverlay) [XYCLCurrentOverlay finishImmediately];
    XYCLLaunchOverlay *overlay = [XYCLLaunchOverlay new];
    XYCLCurrentOverlay = overlay;
    [overlay presentInScene:scene gameVersion:version.length ? version : @"26.3"];
}

+ (void)end {
    if (XYCLCurrentOverlay) {
        [XYCLCurrentOverlay finishImmediately];
        XYCLCurrentOverlay = nil;
    }
}

- (void)presentInScene:(UIWindowScene *)scene gameVersion:(NSString *)version {
    NSString *versionString = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    self.appVersion = versionString.length ? versionString : @"0.00.7";
    self.gameVersion = version;
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    self.logPath = [docs.firstObject stringByAppendingPathComponent:@"engine.log"];
    self.window = [[UIWindow alloc] initWithWindowScene:scene];
    self.window.frame = scene.coordinateSpace.bounds;
    self.window.windowLevel = UIWindowLevelNormal + 10;
    self.window.backgroundColor = UIColor.blackColor;
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.blackColor;
    self.window.rootViewController = controller;
    UIView *root = controller.view;
    CGRect bounds = self.window.bounds;
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    XYCLLaunchBackgroundView *background = [[XYCLLaunchBackgroundView alloc] initWithFrame:bounds];
    background.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    CAGradientLayer *gradient = (CAGradientLayer *)background.layer;
    gradient.colors = @[(id)[UIColor colorWithRed:10.0 / 255.0 green:16.0 / 255.0 blue:24.0 / 255.0 alpha:1.0].CGColor,
                        (id)[UIColor colorWithRed:19.0 / 255.0 green:29.0 / 255.0 blue:43.0 / 255.0 alpha:1.0].CGColor];
    gradient.startPoint = CGPointMake(0.5, 0.0);
    gradient.endPoint = CGPointMake(0.5, 1.0);
    [root addSubview:background];
    UILabel *title = [UILabel new];
    title.attributedText = [[NSAttributedString alloc] initWithString:@"XYCL LAUNCHER" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:24.0 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: [UIColor colorWithRed:0.92 green:0.95 blue:0.98 alpha:1.0],
        NSKernAttributeName: @3.0
    }];
    title.textAlignment = NSTextAlignmentCenter;
    title.frame = CGRectMake(24.0, height * 0.10, width - 48.0, 34.0);
    [root addSubview:title];
    UILabel *subtitle = [UILabel new];
    subtitle.text = [NSString stringWithFormat:@"v%@   ·   Minecraft %@", self.appVersion, self.gameVersion];
    subtitle.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    subtitle.textColor = [UIColor colorWithRed:0.56 green:0.64 blue:0.72 alpha:1.0];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.frame = CGRectMake(24.0, CGRectGetMaxY(title.frame) + 6.0, width - 48.0, 20.0);
    [root addSubview:subtitle];
    CGFloat terminalWidth = MIN(width - 64.0, 960.0);
    CGFloat terminalHeight = MAX(120.0, MIN(height * 0.30, 280.0));
    CGRect terminalFrame = CGRectMake((width - terminalWidth) / 2.0, MAX(CGRectGetMaxY(subtitle.frame) + 22.0, height * 0.26), terminalWidth, terminalHeight);
    UIView *terminal = [[UIView alloc] initWithFrame:terminalFrame];
    terminal.backgroundColor = [UIColor colorWithRed:0.03 green:0.05 blue:0.08 alpha:0.78];
    terminal.layer.cornerRadius = 12.0;
    terminal.layer.borderWidth = 1.0;
    terminal.layer.borderColor = [UIColor colorWithRed:0.11 green:0.18 blue:0.25 alpha:1.0].CGColor;
    terminal.clipsToBounds = YES;
    [root addSubview:terminal];
    self.logView = [[UITextView alloc] initWithFrame:CGRectInset(terminal.bounds, 12.0, 10.0)];
    self.logView.backgroundColor = UIColor.clearColor;
    self.logView.textColor = [UIColor colorWithRed:0.76 green:0.82 blue:0.88 alpha:1.0];
    self.logView.font = [UIFont monospacedSystemFontOfSize:10.0 weight:UIFontWeightRegular];
    self.logView.editable = NO;
    self.logView.selectable = NO;
    self.logView.scrollEnabled = YES;
    self.logView.userInteractionEnabled = NO;
    self.logView.showsVerticalScrollIndicator = NO;
    self.logView.showsHorizontalScrollIndicator = NO;
    self.logView.textContainerInset = UIEdgeInsetsZero;
    self.logView.textContainer.lineFragmentPadding = 0.0;
    [terminal addSubview:self.logView];
    self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressView.frame = CGRectMake(terminalFrame.origin.x, CGRectGetMaxY(terminalFrame) + 22.0, terminalWidth, 6.0);
    self.progressView.transform = CGAffineTransformMakeScale(1.0, 2.2);
    self.progressView.progressTintColor = [UIColor colorWithRed:0.24 green:0.58 blue:1.0 alpha:1.0];
    self.progressView.trackTintColor = [UIColor colorWithRed:0.10 green:0.16 blue:0.23 alpha:1.0];
    self.progressView.progress = 0.05;
    [root addSubview:self.progressView];
    UILabel *hint = [UILabel new];
    hint.text = @"正在加载游戏，请勿退出本页面\n首次启动需要解压资源，请耐心等待";
    hint.numberOfLines = 2;
    hint.textAlignment = NSTextAlignmentCenter;
    hint.font = [UIFont systemFontOfSize:11.0];
    hint.textColor = [UIColor colorWithRed:0.50 green:0.57 blue:0.65 alpha:1.0];
    hint.frame = CGRectMake(24.0, CGRectGetMaxY(self.progressView.frame) + 12.0, width - 48.0, 34.0);
    [root addSubview:hint];
    UILabel *footer = [UILabel new];
    footer.text = @"XYCL 启动器正在启动游戏，请稍候";
    footer.font = [UIFont systemFontOfSize:11.0];
    footer.textColor = [UIColor colorWithRed:0.58 green:0.65 blue:0.72 alpha:1.0];
    footer.textAlignment = NSTextAlignmentCenter;
    footer.frame = CGRectMake(24.0, height - 34.0, width - 48.0, 18.0);
    [root addSubview:footer];
    self.startedAt = CFAbsoluteTimeGetCurrent();
    self.firstFrameAt = 0.0;
    self.ending = NO;
    self.window.alpha = 1.0;
    self.window.hidden = NO;
    [self tick];
    self.timer = [NSTimer timerWithTimeInterval:0.25 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)tick {
    if (self.ending) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSData *data = [NSData dataWithContentsOfFile:self.logPath];
    NSString *text = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
    if (!text) text = @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        @"======= System =======",
        [NSString stringWithFormat:@"XYCL LAUNCHER · V%@", self.appVersion],
        [NSString stringWithFormat:@"Apple %@ · %@ %@", UIDevice.currentDevice.model, UIDevice.currentDevice.systemName, UIDevice.currentDevice.systemVersion],
        @"======= Game Info =======",
        @"BundleId: com.meteor8324.mandarin8967",
        [NSString stringWithFormat:@"Engine: Minecraft %@", self.gameVersion],
        @"========================", nil];
    if (text.length) {
        NSArray<NSString *> *all = [text componentsSeparatedByString:@"\n"];
        NSUInteger start = all.count > 400 ? all.count - 400 : 0;
        for (NSUInteger i = start; i < all.count; i++) {
            NSString *line = all[i];
            if (line.length > 220) line = [line substringToIndex:220];
            [lines addObject:line];
        }
    }
    NSString *display = [lines componentsJoinedByString:@"\n"];
    if (![display isEqualToString:self.lastText]) {
        self.lastText = display;
        self.logView.text = display;
        if (display.length) [self.logView scrollRangeToVisible:NSMakeRange(display.length, 0)];
    }
    float value = 0.06f;
    if ([text containsString:@"UI bundle ready"]) value = 0.28f;
    if ([text containsString:@"core-ready"]) value = 0.48f;
    if ([text containsString:@"resources loaded"]) value = 0.68f;
    if ([text containsString:@"world renderer ready"]) value = 0.84f;
    BOOL firstFrame = [text containsString:@"presenting the first frame"] || [text containsString:@"first frame after"];
    if (firstFrame) {
        value = 0.98f;
        if (self.firstFrameAt <= 0.0) self.firstFrameAt = now;
    }
    if (value > self.progressView.progress) [self.progressView setProgress:value animated:YES];
    if ([text containsString:@"NCLR engine returned"] || [text containsString:@"engine returned"]) {
        [self finishAnimated];
        return;
    }
    if (self.firstFrameAt > 0.0 && now - self.firstFrameAt >= 0.9) {
        [self finishAnimated];
        return;
    }
    if (now - self.startedAt >= 180.0) [self finishAnimated];
}

- (void)finishAnimated {
    if (self.ending) return;
    self.ending = YES;
    [self.timer invalidate];
    self.timer = nil;
    if (XYCLCurrentOverlay == self) XYCLCurrentOverlay = nil;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.45 animations:^{
        weakSelf.window.alpha = 0.0;
    } completion:^(BOOL finished) {
        weakSelf.window.hidden = YES;
        weakSelf.window.rootViewController = nil;
    }];
}

- (void)finishImmediately {
    if (self.ending) return;
    self.ending = YES;
    [self.timer invalidate];
    self.timer = nil;
    self.window.alpha = 0.0;
    self.window.hidden = YES;
    self.window.rootViewController = nil;
}

- (void)dealloc {
    [self.timer invalidate];
}

@end
