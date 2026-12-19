#import <Foundation/Foundation.h>

NSDictionary *XYCLNetRoutes(BOOL force, NSError **error);
NSDictionary *XYCLNetCatalog(BOOL force, NSError **error);
NSString *XYCLNetRegion(void);
NSArray<NSString *> *XYCLNetCandidateURLs(NSString *url);
NSString *XYCLNetSHA256ForFile(NSString *path);
BOOL XYCLNetDownload(NSString *url, NSString *destination, NSString *sha256, unsigned long long size,
                     void (^progress)(unsigned long long received, unsigned long long total, NSString *route),
                     BOOL (^cancelled)(void), NSError **error);
BOOL XYCLNetExtractTar(NSString *tarPath, NSString *destination, void (^progress)(float value), NSError **error);
BOOL XYCLNetEnsureBasePackage(NSString *cacheDir, void (^progress)(NSString *line, float value),
                              BOOL (^cancelled)(void), NSError **error);
