#import <UIKit/UIKit.h>

@class XYCLWebViewController;

@interface XYCLBridge : NSObject
- (instancetype)initWithController:(XYCLWebViewController *)controller;
- (void)bootstrap;
- (id)call:(NSString *)method args:(NSArray *)args;
- (void)handleAsyncMessage:(NSDictionary *)body;
@end
