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
NSString *XYCLControlsStateJSON(NSString * _Nullable layoutName);
NSString *XYCLControlsSelectLayout(NSString *name);
NSString *XYCLControlsSaveLayoutPayload(NSString *payload);
NSString *XYCLControlsDeleteLayout(NSString *name);

NS_ASSUME_NONNULL_END
