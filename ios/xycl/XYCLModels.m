#import <Foundation/Foundation.h>

@interface XYCLVersion : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *gameVersion;
@property (nonatomic, copy) NSString *loader;
@property (nonatomic, assign) BOOL installed;
- (NSDictionary *)dictionary;
+ (instancetype)fromDictionary:(NSDictionary *)dictionary;
@end

@implementation XYCLVersion
- (NSDictionary *)dictionary {
    return @{
        @"identifier" : self.identifier ?: @"",
        @"name" : self.name ?: @"",
        @"gameVersion" : self.gameVersion ?: @"",
        @"loader" : self.loader ?: @"Vanilla",
        @"installed" : @(self.installed),
    };
}
+ (instancetype)fromDictionary:(NSDictionary *)dictionary {
    XYCLVersion *version = [[XYCLVersion alloc] init];
    version.identifier = NCLRString(dictionary[@"identifier"]) ?: @"";
    version.name = NCLRString(dictionary[@"name"]) ?: version.identifier;
    version.gameVersion = NCLRString(dictionary[@"gameVersion"]) ?: version.identifier;
    version.loader = NCLRString(dictionary[@"loader"]) ?: @"Vanilla";
    version.installed = [dictionary[@"installed"] boolValue];
    return version;
}
@end

@interface XYCLMod : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) unsigned long long size;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL versionMismatch;
@property (nonatomic, copy) NSString *identifier;
@end

@implementation XYCLMod
@end
