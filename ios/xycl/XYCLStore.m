#import <Foundation/Foundation.h>

extern char *horizon_ios_local_mod_info(const char *path);
extern void nclr_community_free(char *result);

@interface XYCLStore : NSObject
@property (nonatomic, strong) NSMutableArray<XYCLVersion *> *versions;
@property (nonatomic, strong) NSMutableArray<XYCLMod *> *mods;
@property (nonatomic, copy) NSString *selectedVersion;
@property (nonatomic, copy) NSString *clientId;
+ (instancetype)shared;
- (void)save;
- (XYCLVersion *)selected;
- (void)selectVersion:(XYCLVersion *)version;
- (XYCLVersion *)addVersionNamed:(NSString *)name game:(NSString *)game loader:(NSString *)loader;
- (void)deleteVersion:(XYCLVersion *)version;
- (void)reloadMods;
- (void)migrateLegacyMods;
- (BOOL)importModAtURL:(NSURL *)url error:(NSString **)error;
- (void)deleteMod:(XYCLMod *)mod;
- (void)setMod:(XYCLMod *)mod enabled:(BOOL)enabled;
- (NSString *)versionsDirectory;
- (NSString *)modsDirectory;
- (NSString *)configPath;
@end

static NSDictionary *XYCLLocalModInfo(NSString *path) {
    char *raw = horizon_ios_local_mod_info(path.fileSystemRepresentation);
    if (!raw) return nil;
    NSData *data = [NSData dataWithBytes:raw length:strlen(raw)];
    nclr_community_free(raw);
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

@implementation XYCLStore
+ (instancetype)shared {
    static XYCLStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [[XYCLStore alloc] init]; });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _versions = [NSMutableArray array];
        _mods = [NSMutableArray array];
        [self load];
    }
    return self;
}

- (NSString *)versionsDirectory {
    NSString *path = [NCLRDocuments() stringByAppendingPathComponent:@"versions"];
    NCLRCreateDirectory(path);
    return path;
}
- (NSString *)modsDirectory {
    NSString *path = [NCLRDocuments() stringByAppendingPathComponent:@"horizon-mods"];
    NCLRCreateDirectory(path);
    return path;
}
- (NSString *)configPath {
    return [NCLRDocuments() stringByAppendingPathComponent:@"nclr-launcher.json"];
}
- (void)load {
    NSString *savedClientId = [[NSUserDefaults standardUserDefaults] stringForKey:kNCLRClientKey];
    self.clientId = savedClientId.length > 0 ? savedClientId : kNCLRDefaultClientID;
    NSData *data = [NSData dataWithContentsOfFile:self.configPath];
    id json = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([json isKindOfClass:NSDictionary.class]) {
        for (id item in ((NSDictionary *)json)[@"versions"] ?: @[]) {
            if ([item isKindOfClass:NSDictionary.class]) [self.versions addObject:[XYCLVersion fromDictionary:item]];
        }
        self.selectedVersion = NCLRString(((NSDictionary *)json)[@"selectedVersion"]) ?: @"";
    }
    if (self.versions.count == 0) {
        XYCLVersion *version = [[XYCLVersion alloc] init];
        version.identifier = @"26.3";
        version.name = @"Minecraft 26.3";
        version.gameVersion = @"26.3";
        version.loader = @"Vanilla";
        version.installed = NO;
        [self.versions addObject:version];
        self.selectedVersion = version.identifier;
        [self save];
    }
    if (self.selectedVersion.length == 0) self.selectedVersion = self.versions.firstObject.identifier;
    [self migrateLegacyMods];
    [self reloadMods];
}
- (void)save {
    NSMutableArray *items = [NSMutableArray array];
    for (XYCLVersion *version in self.versions) [items addObject:[version dictionary]];
    NSDictionary *json = @{ @"versions": items, @"selectedVersion": self.selectedVersion ?: @"" };
    NSData *data = [NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:self.configPath atomically:YES];
    [[NSUserDefaults standardUserDefaults] setObject:self.clientId ?: @"" forKey:kNCLRClientKey];
}
- (XYCLVersion *)selected {
    for (XYCLVersion *version in self.versions) {
        if ([version.identifier isEqualToString:self.selectedVersion]) return version;
    }
    return self.versions.firstObject;
}
- (void)selectVersion:(XYCLVersion *)version {
    self.selectedVersion = version.identifier;
    [self save];
}
- (XYCLVersion *)addVersionNamed:(NSString *)name game:(NSString *)game loader:(NSString *)loader {
    NSString *base = name.length > 0 ? name : game;
    NSString *identifier = [[base lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@"-"];
    identifier = [[identifier componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@"-"];
    if (identifier.length == 0) identifier = [NSString stringWithFormat:@"version-%lu", (unsigned long)self.versions.count + 1];
    XYCLVersion *version = [[XYCLVersion alloc] init];
    version.identifier = identifier;
    version.name = name.length > 0 ? name : [NSString stringWithFormat:@"Minecraft %@", game];
    version.gameVersion = game.length > 0 ? game : @"26.3";
    version.loader = loader.length > 0 ? loader : @"Vanilla";
    version.installed = NO;
    [self.versions addObject:version];
    NCLRCreateDirectory([[self versionsDirectory] stringByAppendingPathComponent:identifier]);
    [self save];
    return version;
}
- (void)deleteVersion:(XYCLVersion *)version {
    [self.versions removeObject:version];
    if ([self.selectedVersion isEqualToString:version.identifier]) self.selectedVersion = self.versions.firstObject.identifier ?: @"";
    [self save];
}
- (void)migrateLegacyMods {
    NSString *legacy = [NCLRDocuments() stringByAppendingPathComponent:@"mods"];
    for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:legacy error:nil]) {
        if (![file.pathExtension.lowercaseString isEqualToString:@"hmod"]) continue;
        NSString *destination = [self.modsDirectory stringByAppendingPathComponent:file];
        if (![[NSFileManager defaultManager] fileExistsAtPath:destination]) {
            [[NSFileManager defaultManager] copyItemAtPath:[legacy stringByAppendingPathComponent:file] toPath:destination error:nil];
        }
    }
}
- (void)reloadMods {
    [self.mods removeAllObjects];
    NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.modsDirectory error:nil];
    NSDictionary *enabled = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"NCLRModsEnabled"] ?: @{};
    NSDictionary *switches = NCLRReadModSwitches();
    for (NSString *file in files) {
        if (![file.pathExtension.lowercaseString isEqualToString:@"hmod"]) continue;
        NSString *path = [self.modsDirectory stringByAppendingPathComponent:file];
        NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        XYCLMod *mod = [[XYCLMod alloc] init];
        mod.name = file;
        mod.path = path;
        mod.size = [attributes[NSFileSize] unsignedLongLongValue];
        NSDictionary *info = XYCLLocalModInfo(path);
        mod.identifier = NCLRString(info[@"id"]) ?: file.stringByDeletingPathExtension;
        mod.versionMismatch = [info[@"versionMismatch"] boolValue];
        NSNumber *gameSwitch = switches[mod.identifier];
        mod.enabled = gameSwitch != nil ? gameSwitch.boolValue : [enabled[file] boolValue];
        [self.mods addObject:mod];
    }
    [self.mods sortUsingComparator:^NSComparisonResult(XYCLMod *a, XYCLMod *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
}
- (BOOL)importModAtURL:(NSURL *)url error:(NSString **)error {
    if (![url.pathExtension.lowercaseString isEqualToString:@"hmod"]) {
        if (error) *error = @"Horizon 只加载 .hmod 模组；Java .jar 需要先用 horizon-port-pack 移植。";
        return NO;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *destination = [self.modsDirectory stringByAppendingPathComponent:url.lastPathComponent];
    [[NSFileManager defaultManager] removeItemAtPath:destination error:nil];
    NSError *copyError = nil;
    BOOL ok = [[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:destination] error:&copyError];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!ok && error) *error = copyError.localizedDescription ?: @"无法导入模组";
    if (ok) {
        [self reloadMods];
        for (XYCLMod *mod in self.mods) {
            if ([mod.name isEqualToString:url.lastPathComponent]) { [self setMod:mod enabled:YES]; break; }
        }
    }
    return ok;
}
- (void)deleteMod:(XYCLMod *)mod {
    NCLRWriteModSwitch(mod.identifier, NO, YES);
    [[NSFileManager defaultManager] removeItemAtPath:mod.path error:nil];
    [self reloadMods];
}
- (void)setMod:(XYCLMod *)mod enabled:(BOOL)enabled {
    NSMutableDictionary *values = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"NCLRModsEnabled"] mutableCopy] ?: [NSMutableDictionary dictionary];
    values[mod.name] = @(enabled);
    [[NSUserDefaults standardUserDefaults] setObject:values forKey:@"NCLRModsEnabled"];
    NCLRWriteModSwitch(mod.identifier, enabled, NO);
    mod.enabled = enabled;
}
@end
