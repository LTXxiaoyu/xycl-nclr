#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

void XYCLControlsPrepareEnvironment(void);
BOOL XYCLControlsApplyActiveLayout(void);
BOOL XYCLControlsApplyLayoutDictionary(NSDictionary *layout);
void XYCLControlsPresentEditor(UIViewController *presenter);
void XYCLControlsResetToDefault(void);
BOOL XYCLControlsImportLayoutFromPath(NSString *path);
BOOL XYCLControlsExportActiveLayout(void);
NSString *XYCLControlsActiveLayoutPath(void);

NS_ASSUME_NONNULL_END
