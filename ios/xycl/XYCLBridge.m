#import "XYCLBridge.h"
#import "XYCLWebViewController.h"
#import "XYCLControls.h"
#import "XYCLNet.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <AVFoundation/AVFoundation.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <string.h>

@interface XYCLBridge () <UIDocumentPickerDelegate>
@property (nonatomic, weak) XYCLWebViewController *controller;
@property (nonatomic, assign) NSTimeInterval prepToastLastTime;
@property (nonatomic, copy) NSString *prepToastLastMessage;
@property (nonatomic, strong) AVAudioPlayer *audioPlayer;
@property (nonatomic, copy) NSString *pendingBackgroundKind;
@property (nonatomic, assign) BOOL rustInstalling;
@property (nonatomic, assign) BOOL pendingSkinPick;
@property (nonatomic, assign) BOOL pendingControlPick;
@property (nonatomic, assign) BOOL pendingShaderPick;
- (void)installLoader:(NSString *)loader mc:(NSString *)mc seq:(id)seq;
- (void)openControlsEditor;
- (void)notifyLoaderProgress:(id)seq percent:(NSInteger)percent label:(NSString *)label;
- (void)notifyLoaderInstalled:(id)seq ok:(BOOL)ok message:(NSString *)message;
- (NSString *)accountsJSON;
- (NSArray *)logEntries;
- (NSString *)clearCache;
- (NSString *)listDirectoryExJSON:(NSString *)path kind:(NSString *)kind;
- (NSString *)listSkinsJSON;
- (NSString *)importSkinAtPath:(NSString *)path;
- (BOOL)copySkinFromPath:(NSString *)source fileName:(NSString **)outName error:(NSString **)outError;
- (id)deleteSkinNamed:(NSString *)name;
- (void)pickSkin;
- (void)pickControlLayout;
- (void)pickShaderPack;
- (NSString *)shaderPacksJSON;
- (NSString *)setShaderPackNamed:(NSString *)name;
- (NSString *)deleteShaderPackNamed:(NSString *)name;
- (BOOL)copyShaderPackFromPath:(NSString *)sourcePath fileName:(NSString **)outName error:(NSString **)outError;
- (UIViewController *)topPresenter;
- (void)alertTitle:(NSString *)title message:(NSString *)message;
- (void)showPreparationMessage:(NSString *)message;
- (void)hidePreparation;
- (void)performLaunch;
- (void)shareLogPath:(NSString *)path;
- (void)downloadFileURL:(NSString *)urlString filename:(NSString *)filename;
- (void)notifyDownload:(NSString *)filename success:(BOOL)success message:(NSString *)message;
- (void)fetchAsyncURL:(NSString *)urlString requestId:(id)requestId;
- (NSString *)fetchTextSync:(NSString *)urlString;
- (void)playSoundNamed:(NSString *)name;
- (void)pickBackgroundOfKind:(NSString *)kind;
- (void)storeBackgroundPath:(NSString *)urlPath kind:(NSString *)kind;
- (void)reloadStorage;
- (void)catalogDownloadMod:(NSString *)identifier title:(NSString *)title;
@end

static NSString *XYCLJSONString(id object) {
    if (!object || ![NSJSONSerialization isValidJSONObject:object]) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static id XYCLParseJSON(NSString *string) {
    if (![string isKindOfClass:NSString.class] || string.length == 0) return nil;
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static NSString *XYCLJSArg(id object) {
    NSArray *wrapper = @[object ?: NSNull.null];
    NSData *data = [NSJSONSerialization dataWithJSONObject:wrapper options:0 error:nil];
    if (!data) return @"null";
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text.length >= 2) return [text substringWithRange:NSMakeRange(1, text.length - 2)];
    return @"null";
}

static NSString *XYCLDocsPath(void) {
    NSString *path = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return path.length ? path : NSTemporaryDirectory();
}

static NSString *XYCLResolvedPath(NSString *path) {
    if (![path isKindOfClass:NSString.class]) return XYCLDocsPath();
    NSString *text = [path stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) return XYCLDocsPath();
    if ([text hasPrefix:@"/"]) return [text stringByStandardizingPath];
    if ([text hasPrefix:@"file://"]) {
        NSURL *url = [NSURL URLWithString:text];
        if (url.isFileURL && url.path.length) return url.path;
    }
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    return [[XYCLDocsPath() stringByAppendingPathComponent:trimmed] stringByStandardizingPath];
}

static NSString *XYCLRelativePath(NSString *path) {
    NSString *docs = XYCLDocsPath();
    if ([path isEqualToString:docs]) return @"";
    NSString *prefix = [docs stringByAppendingString:@"/"];
    if ([path hasPrefix:prefix]) return [path substringFromIndex:prefix.length];
    return path ?: @"";
}

static id XYCLArg(NSArray *args, NSUInteger index) {
    return index < args.count ? args[index] : nil;
}

static NSString *XYCLStringArg(NSArray *args, NSUInteger index) {
    id value = XYCLArg(args, index);
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return @"";
}

static BOOL XYCLBoolArg(NSArray *args, NSUInteger index) {
    id value = XYCLArg(args, index);
    if ([value isKindOfClass:NSNumber.class]) return [value boolValue];
    if ([value isKindOfClass:NSString.class]) {
        NSString *text = [value lowercaseString];
        return [text isEqualToString:@"true"] || [text isEqualToString:@"1"] || [text isEqualToString:@"yes"] || [text isEqualToString:@"on"];
    }
    return NO;
}

static NSInteger XYCLIntegerArg(NSArray *args, NSUInteger index) {
    id value = XYCLArg(args, index);
    if ([value isKindOfClass:NSNumber.class]) return [value integerValue];
    if ([value isKindOfClass:NSString.class]) return [value integerValue];
    return 0;
}

static double XYCLDoubleArg(NSArray *args, NSUInteger index) {
    id value = XYCLArg(args, index);
    if ([value isKindOfClass:NSNumber.class]) return [value doubleValue];
    if ([value isKindOfClass:NSString.class]) return [value doubleValue];
    return 0;
}

static NSUInteger XYCLRemoveItem(NSFileManager *fm, NSString *path) {
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    NSUInteger count = 0;
    if (isDirectory) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:path error:nil]) {
            count += XYCLRemoveItem(fm, [path stringByAppendingPathComponent:name]);
        }
    }
    if ([fm removeItemAtPath:path error:nil]) count++;
    return count;
}

static NSString *XYCLWifiAddress(void) {
    NSString *fallback = @"";
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return @"";
    for (struct ifaddrs *entry = interfaces; entry; entry = entry->ifa_next) {
        if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_INET) continue;
        char address[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *addr = (struct sockaddr_in *)entry->ifa_addr;
        if (!inet_ntop(AF_INET, &addr->sin_addr, address, sizeof(address))) continue;
        NSString *ip = [NSString stringWithUTF8String:address];
        if (!ip.length) continue;
        if (strcmp(entry->ifa_name, "en0") == 0) { fallback = ip; break; }
        if (fallback.length == 0 && strcmp(entry->ifa_name, "lo0") != 0) fallback = ip;
    }
    freeifaddrs(interfaces);
    return fallback ?: @"";
}

static NSString *XYCLSoundURL(NSString *name) {
    if (![name isKindOfClass:NSString.class] || name.length == 0) return nil;
    NSString *clean = name.lastPathComponent;
    NSString *path = [[NSBundle mainBundle] pathForResource:clean ofType:nil inDirectory:@"sounds"];
    if (path.length == 0) path = [[NSBundle mainBundle] pathForResource:clean ofType:nil];
    return path;
}

static NSString *XYCLShaderPacksDirectory(void) {
    return [XYCLDocsPath() stringByAppendingPathComponent:@"shaderpacks"];
}

static NSString *XYCLGraphicsConfigPath(void) {
    return [XYCLDocsPath() stringByAppendingPathComponent:@"horizon-graphics.txt"];
}

static unsigned long long XYCLDirectorySize(NSString *path) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    if (!isDirectory) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        return [attrs[NSFileSize] unsignedLongLongValue];
    }
    unsigned long long total = 0;
    for (NSString *name in [fm contentsOfDirectoryAtPath:path error:nil] ?: @[]) {
        total += XYCLDirectorySize([path stringByAppendingPathComponent:name]);
    }
    return total;
}

static BOOL XYCLIsShaderPackDirectory(NSString *path, NSString **outType) {
    NSString *shaders = [path stringByAppendingPathComponent:@"shaders"];
    BOOL isDir = NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:shaders isDirectory:&isDir] && isDir) {
        if (outType) *outType = @"classic";
        return YES;
    }
    if ([fm fileExistsAtPath:[path stringByAppendingPathComponent:@"horizon-shaders.toml"]]) {
        if (outType) *outType = @"horizon";
        return YES;
    }
    return NO;
}

static NSArray<NSDictionary *> *XYCLScanShaderPacks(void) {
    NSString *root = XYCLShaderPacksDirectory();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray *names = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    NSMutableArray *horizon = [NSMutableArray array];
    NSMutableArray *classic = [NSMutableArray array];
    for (NSString *name in names) {
        if (!name.length || [name hasPrefix:@"."]) continue;
        NSString *path = [root stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:path isDirectory:&isDir]) continue;
        NSString *type = nil;
        if (isDir) {
            if (!XYCLIsShaderPackDirectory(path, &type)) continue;
        } else {
            NSString *ext = name.pathExtension.lowercaseString;
            if ([ext isEqualToString:@"zip"]) type = @"classic";
            else if ([ext isEqualToString:@"hshader"]) type = @"horizon";
            else continue;
        }
        NSDictionary *entry = @{@"name": name, @"type": type, @"size": @(XYCLDirectorySize(path))};
        if ([type isEqualToString:@"horizon"]) [horizon addObject:entry];
        else [classic addObject:entry];
    }
    NSSortDescriptor *sort = [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedCaseInsensitiveCompare:)];
    NSMutableArray *items = [NSMutableArray arrayWithArray:[horizon sortedArrayUsingDescriptors:@[sort]]];
    [items addObjectsFromArray:[classic sortedArrayUsingDescriptors:@[sort]]];
    return items;
}

static NSString *XYCLReadShaderPackSelection(void) {
    NSString *text = [NSString stringWithContentsOfFile:XYCLGraphicsConfigPath() encoding:NSUTF8StringEncoding error:nil] ?: @"";
    for (NSString *rawLine in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = [rawLine hasSuffix:@"\r"] ? [rawLine substringToIndex:rawLine.length - 1] : rawLine;
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([trimmed hasPrefix:@"pickedShaderPack:"]) {
            return [[trimmed substringFromIndex:@"pickedShaderPack:".length] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
        }
    }
    return @"";
}

static BOOL XYCLWriteShaderPackSelection(NSString *value) {
    NSString *path = XYCLGraphicsConfigPath();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    if (![fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error]) return NO;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    BOOL crlf = [text containsString:@"\r\n"];
    NSArray *rawLines = text.length ? [text componentsSeparatedByString:@"\n"] : @[];
    NSMutableArray *out = [NSMutableArray array];
    BOOL replaced = NO;
    BOOL endsWithNewline = [text hasSuffix:@"\n"];
    for (NSUInteger index = 0; index < rawLines.count; index++) {
        NSString *raw = rawLines[index];
        if (index + 1 == rawLines.count && endsWithNewline && raw.length == 0) continue;
        NSString *core = [raw hasSuffix:@"\r"] ? [raw substringToIndex:raw.length - 1] : raw;
        NSString *trimmed = [core stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([trimmed hasPrefix:@"pickedShaderPack:"]) {
            if (!replaced) {
                NSString *line = [@"pickedShaderPack:" stringByAppendingString:value ?: @""];
                [out addObject:crlf ? [line stringByAppendingString:@"\r"] : line];
                replaced = YES;
            }
            continue;
        }
        [out addObject:raw];
    }
    if (!replaced) {
        NSString *line = [@"pickedShaderPack:" stringByAppendingString:value ?: @""];
        [out addObject:crlf ? [line stringByAppendingString:@"\r"] : line];
    }
    NSString *result = [[out componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    return [result writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

@implementation XYCLBridge

- (instancetype)initWithController:(XYCLWebViewController *)controller {
    self = [super init];
    if (self) {
        _controller = controller;
    }
    return self;
}

- (void)bootstrap {
    [self reloadStorage];
}

- (void)reloadStorage {
}

#pragma mark - Accounts

- (NSString *)accountsJSON {
    XYCLAUTH *auth = [XYCLAUTH shared];
    NSMutableArray *list = [NSMutableArray array];
    NSString *current = @"";
    NSDictionary *selected = auth.selectedAccount;
    if ([selected isKindOfClass:NSDictionary.class]) current = selected[@"name"] ?: @"";
    for (id item in auth.accounts) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *name = item[@"name"];
        if (![name isKindOfClass:NSString.class] || name.length == 0) continue;
        [list addObject:@{@"name": name}];
    }
    return XYCLJSONString(@{@"current": current, @"accounts": list}) ?: @"{}";
}

- (id)createAccountNamed:(NSString *)rawName {
    NSString *name = [rawName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!NCLRIsValidPlayerName(name)) {
        return @{@"ok": @NO, @"err": @"名字只能包含字母、数字和下划线，长度 1-16"};
    }
    XYCLAUTH *auth = [XYCLAUTH shared];
    NSDictionary *profile = nil;
    for (id item in NCLROfflineProfiles()) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        if ([item[@"name"] isEqualToString:name]) { profile = item; break; }
    }
    if (!profile) {
        NCLRCreateDirectory(NCLROfflineDirectory());
        NSString *file = [NSString stringWithFormat:@"nclr-%@.json", [[NSUUID UUID] UUIDString].lowercaseString];
        profile = @{@"name": name, @"uuid": NCLROfflineUUID(name) ?: @"", @"file": file, @"cape": @""};
        if (!NCLRSaveOfflineProfile(profile, @"", NO)) {
            return @{@"ok": @NO, @"err": @"创建离线账户失败"};
        }
    }
    [auth selectAccount:NCLRTypedOfflineAccount(profile)];
    NSDictionary *state = XYCLParseJSON([self accountsJSON]) ?: @{};
    return @{@"ok": @YES, @"current": state[@"current"] ?: name, @"accounts": state[@"accounts"] ?: @[]};
}

- (id)selectAccountNamed:(NSString *)name {
    XYCLAUTH *auth = [XYCLAUTH shared];
    for (id item in auth.accounts) {
        if ([item isKindOfClass:NSDictionary.class] && [item[@"name"] isEqualToString:name]) {
            [auth selectAccount:item];
            return @YES;
        }
    }
    return @NO;
}

- (id)deleteAccountNamed:(NSString *)name {
    XYCLAUTH *auth = [XYCLAUTH shared];
    for (id item in [auth.accounts copy]) {
        if ([item isKindOfClass:NSDictionary.class] && [item[@"name"] isEqualToString:name]) {
            [auth removeAccount:item];
            break;
        }
    }
    if (!auth.selectedAccount && auth.accounts.count > 0) {
        [auth selectAccount:auth.accounts.firstObject];
    }
    return @YES;
}

#pragma mark - Versions and mods

- (NSString *)installedVersionsJSON {
    XYCLStore *store = [XYCLStore shared];
    if (store.versions.count == 0) {
        [store addVersionNamed:@"Minecraft 26.3" game:@"26.3" loader:@"Vanilla"];
    }
    NSMutableArray *versions = [NSMutableArray array];
    for (XYCLVersion *version in store.versions) {
        NSString *value = version.gameVersion.length ? version.gameVersion : version.identifier;
        if (value.length && ![versions containsObject:value]) [versions addObject:value];
    }
    return XYCLJSONString(versions) ?: @"[]";
}

- (id)selectVersionNamed:(NSString *)name {
    XYCLStore *store = [XYCLStore shared];
    for (XYCLVersion *version in store.versions) {
        if ([version.identifier isEqualToString:name] || [version.gameVersion isEqualToString:name] || [version.name isEqualToString:name]) {
            [store selectVersion:version];
            return @YES;
        }
    }
    return @NO;
}

- (id)deleteVersionNamed:(NSString *)name {
    if ([name isEqualToString:@"26.3"] || name.length == 0) return @NO;
    XYCLStore *store = [XYCLStore shared];
    for (XYCLVersion *version in [store.versions copy]) {
        if ([version.identifier isEqualToString:name] || [version.gameVersion isEqualToString:name] || [version.name isEqualToString:name]) {
            [store deleteVersion:version];
            return @YES;
        }
    }
    return @NO;
}

- (NSString *)modsJSON {
    XYCLStore *store = [XYCLStore shared];
    [store reloadMods];
    NSMutableArray *items = [NSMutableArray array];
    for (XYCLMod *mod in store.mods) {
        NSString *title = mod.identifier.length ? mod.identifier : ([mod.name stringByDeletingPathExtension] ?: @"");
        [items addObject:@{
            @"name": mod.name ?: @"",
            @"title": title ?: @"",
            @"enabled": @(mod.enabled),
            @"size": @(mod.size),
            @"loader": @"Horizon",
            @"game": @"26.3",
            @"type": @"mod",
            @"deps": @[]
        }];
    }
    return XYCLJSONString(items) ?: @"[]";
}

- (XYCLMod *)modNamed:(NSString *)name {
    if (name.length == 0) return nil;
    for (XYCLMod *mod in [XYCLStore shared].mods) {
        if ([mod.name isEqualToString:name]) return mod;
    }
    return nil;
}

static NSDictionary *XYCLModCatalogResponse(NSString *query, NSString *category, NSString **errorOut) {
    NSError *error = nil;
    NSDictionary *catalog = XYCLNetCatalog(NO, &error);
    if (![catalog isKindOfClass:[NSDictionary class]]) {
        if (errorOut) *errorOut = error.localizedDescription ?: @"内容仓库暂时无法访问";
        return nil;
    }
    NSArray *items = [catalog[@"items"] isKindOfClass:[NSArray class]] ? catalog[@"items"] : @[];
    XYCLStore *store = [XYCLStore shared];
    [store reloadMods];
    NSMutableSet *installed = [NSMutableSet set];
    for (XYCLMod *mod in store.mods) {
        if (mod.name.length) [installed addObject:mod.name];
    }
    NSArray *tokens = [[query lowercaseString] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *hits = [NSMutableArray array];
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *kind = [item[@"kind"] isKindOfClass:[NSString class]] ? item[@"kind"] : @"";
        if ([kind isEqualToString:@"base"]) continue;
        if (category.length && ![kind isEqualToString:category]) continue;
        NSString *identifier = [item[@"id"] isKindOfClass:[NSString class]] ? item[@"id"] : @"";
        NSString *name = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : identifier;
        NSString *desc = [item[@"description"] isKindOfClass:[NSString class]] ? item[@"description"] : @"";
        NSString *author = [item[@"author"] isKindOfClass:[NSString class]] ? item[@"author"] : @"";
        NSMutableString *hay = [NSMutableString stringWithFormat:@"%@ %@ %@ %@", identifier, name, desc, author];
        id cats = item[@"categories"];
        if ([cats isKindOfClass:[NSArray class]]) [hay appendFormat:@" %@", [cats componentsJoinedByString:@" "]];
        hay = [[hay lowercaseString] mutableCopy];
        BOOL matches = YES;
        for (NSString *token in tokens) {
            if (token.length && [hay rangeOfString:token].location == NSNotFound) { matches = NO; break; }
        }
        if (!matches) continue;
        NSString *url = [item[@"url"] isKindOfClass:[NSString class]] ? item[@"url"] : @"";
        NSString *asset = url.length ? url.lastPathComponent : @"";
        NSNumber *size = [item[@"size"] isKindOfClass:[NSNumber class]] ? item[@"size"] : @0;
        [hits addObject:@{
            @"id": identifier,
            @"title": name,
            @"desc": desc,
            @"author": author,
            @"downloads": @0,
            @"icon": [item[@"icon"] isKindOfClass:[NSString class]] ? item[@"icon"] : @"",
            @"version": [item[@"version"] isKindOfClass:[NSString class]] ? item[@"version"] : @"",
            @"size": size,
            @"installed": @(asset.length && [installed containsObject:asset]),
            @"url": url,
            @"kind": kind
        }];
    }
    return @{@"ok": @YES, @"catalog": @YES, @"hits": hits, @"total": @(hits.count), @"hasMore": @NO, @"loader": @"Horizon", @"version": @"26.3"};
}

- (void)catalogDownloadMod:(NSString *)identifier title:(NSString *)title {
    NSString *wantedTitle = title.length ? title : (identifier ?: @"");
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
            NSString *payload = XYCLJSONString(@{@"ok": @(success), @"message": message ?: @"", @"title": wantedTitle, @"id": identifier ?: @""}) ?: @"{}";
            NSString *js = [NSString stringWithFormat:@"window.xyOnCatalogDone && window.xyOnCatalogDone(%@);", XYCLJSArg(payload)];
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.controller evalJS:js]; });
        };
        if (identifier.length == 0) { finish(NO, @"找不到这个模组"); return; }
        NSError *error = nil;
        NSDictionary *catalog = XYCLNetCatalog(NO, &error);
        if (![catalog isKindOfClass:[NSDictionary class]]) { finish(NO, error.localizedDescription ?: @"内容仓库暂时无法访问"); return; }
        NSArray *items = [catalog[@"items"] isKindOfClass:[NSArray class]] ? catalog[@"items"] : @[];
        NSDictionary *item = nil;
        for (NSDictionary *entry in items) {
            if ([entry isKindOfClass:[NSDictionary class]] && [entry[@"kind"] isEqual:@"mod"] && [entry[@"id"] isEqual:identifier]) { item = entry; break; }
        }
        if (!item) { finish(NO, @"内容仓库中找不到这个模组"); return; }
        NSString *url = [item[@"url"] isKindOfClass:[NSString class]] ? item[@"url"] : @"";
        NSString *asset = url.length ? url.lastPathComponent : @"";
        if (![[asset lowercaseString] hasSuffix:@".hmod"]) { finish(NO, @"这个模组文件格式不受支持"); return; }
        XYCLStore *store = [XYCLStore shared];
        NSString *directory = store.modsDirectory ?: @"";
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *destination = [directory stringByAppendingPathComponent:asset];
        NSString *sha = [item[@"sha256"] isKindOfClass:[NSString class]] ? item[@"sha256"] : @"";
        unsigned long long size = [item[@"size"] respondsToSelector:@selector(unsignedLongLongValue)] ? [item[@"size"] unsignedLongLongValue] : 0;
        __block CFAbsoluteTime lastReport = 0;
        BOOL fetched = XYCLNetDownload(url, destination, sha, size, ^(unsigned long long received, unsigned long long total, NSString *route) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - lastReport < 0.25 && received < total) return;
            lastReport = now;
            NSInteger percent = total > 0 ? (NSInteger)(received * 100ULL / total) : 0;
            NSString *line = [NSString stringWithFormat:@"正在下载 %@ %ld%% · %.1f / %.1f MB", wantedTitle, (long)percent, received / 1048576.0, total / 1048576.0];
            if (route.length) line = [line stringByAppendingFormat:@" · %@", route];
            NSString *payload = XYCLJSONString(@{@"title": wantedTitle, @"pct": @(percent), @"line": line}) ?: @"{}";
            NSString *js = [NSString stringWithFormat:@"window.xyOnCatalogProgress && window.xyOnCatalogProgress(%@);", XYCLJSArg(payload)];
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.controller evalJS:js]; });
        }, ^BOOL{ return NO; }, &error);
        if (!fetched) { finish(NO, error.localizedDescription ?: @"下载失败"); return; }
        [store reloadMods];
        XYCLMod *installedMod = nil;
        for (XYCLMod *mod in store.mods) {
            if ([mod.name isEqualToString:asset]) { installedMod = mod; break; }
        }
        if (installedMod) [store setMod:installedMod enabled:YES];
        NSString *prefix = [identifier stringByAppendingString:@"-"];
        for (XYCLMod *mod in [store.mods copy]) {
            if (![mod.name isEqualToString:asset] && [mod.name hasPrefix:prefix]) [store deleteMod:mod];
        }
        [store reloadMods];
        finish(YES, @"安装完成，已启用");
    });
}

#pragma mark - Logs

- (NSArray *)logEntries {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = XYCLDocsPath();
    NSMutableArray *entries = [NSMutableArray array];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:docs error:nil]) {
        if ([name.pathExtension.lowercaseString isEqualToString:@"log"]) [paths addObject:[docs stringByAppendingPathComponent:name]];
    }
    NSString *logsDir = [docs stringByAppendingPathComponent:@"logs"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:logsDir error:nil]) {
        if ([name.pathExtension.lowercaseString isEqualToString:@"log"]) [paths addObject:[logsDir stringByAppendingPathComponent:name]];
    }
    for (NSString *path in paths) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if (!attrs) continue;
        NSDate *date = attrs[NSFileModificationDate] ?: [NSDate date];
        unsigned long long bytes = [attrs[NSFileSize] unsignedLongLongValue];
        NSString *sizeText;
        if (bytes < 1024) sizeText = [NSString stringWithFormat:@"%llu B", bytes];
        else if (bytes < 1024 * 1024) sizeText = [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
        else sizeText = [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
        [entries addObject:[@{@"path": path, @"name": path.lastPathComponent ?: @"", @"timeText": [formatter stringFromDate:date] ?: @"", @"sizeText": sizeText, @"_date": date} mutableCopy]];
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"_date"] compare:a[@"_date"]];
    }];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        [out addObject:@{@"path": entry[@"path"], @"name": entry[@"name"], @"timeText": entry[@"timeText"], @"sizeText": entry[@"sizeText"]}];
    }
    return out;
}

- (void)uiLog:(NSString *)message {
    if (![message isKindOfClass:NSString.class] || message.length == 0) return;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [formatter stringFromDate:[NSDate date]], message];
    NSString *path = [XYCLDocsPath() stringByAppendingPathComponent:@"xy_ui.log"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) return;
    @try {
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    } @catch (__unused NSException *exception) {
    }
    [handle closeFile];
}

- (void)shareLogPath:(NSString *)selector {
    NSArray *entries = [self logEntries];
    NSMutableArray *chosen = [NSMutableArray array];
    NSString *filter = selector ?: @"";
    for (NSDictionary *entry in entries) {
        if (filter.length == 0 || [filter isEqualToString:@"ALL"] || [filter isEqualToString:@"GAME"] ||
            [filter isEqualToString:entry[@"path"]] || [filter isEqualToString:entry[@"name"]]) {
            [chosen addObject:entry];
        }
    }
    if (chosen.count == 0) [chosen addObjectsFromArray:entries];
    NSMutableString *text = [NSMutableString string];
    for (NSDictionary *entry in chosen) {
        NSString *body = [NSString stringWithContentsOfFile:entry[@"path"] encoding:NSUTF8StringEncoding error:nil];
        [text appendFormat:@"===== %@ (%@) =====\n%@\n\n", entry[@"name"], entry[@"timeText"], body ?: @""];
    }
    if (text.length == 0) [text appendString:@"No logs.\n"];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"xycl-logs.txt"];
    NSError *writeError = nil;
    if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&writeError]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *js = [NSString stringWithFormat:@"window.onLogShared && window.onLogShared(false, %@);", XYCLJSArg(writeError.localizedDescription ?: @"写入日志失败")];
            [self.controller evalJS:js];
        });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = [self topPresenter];
        if (!presenter) {
            [self.controller evalJS:@"window.onLogShared && window.onLogShared(false, 'no presenter');"];
            return;
        }
        UIActivityViewController *controller = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        UIPopoverPresentationController *popover = controller.popoverPresentationController;
        if (popover) {
            popover.sourceView = presenter.view;
            popover.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 0, 0);
            popover.permittedArrowDirections = 0;
        }
        controller.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.controller evalJS:@"window.onLogShared && window.onLogShared(true, '');"];
            });
        };
        [presenter presentViewController:controller animated:YES completion:nil];
    });
}

- (NSString *)clearCache {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = XYCLDocsPath();
    NSUInteger removed = 0;
    NSArray<NSString *> *names = @[@"latestlog.txt", @"latestlog-prev.txt", @"xy_ui.log", @"xy_java.log", @"xy_sdl.log", @"xy_install.log", @"xy_jvm_exit.txt", @".xy_abnormal", @".xy_running", @".xy_render_timeout", @"logs", @"crash-reports"];
    for (NSString *name in names) {
        removed += XYCLRemoveItem(fm, [docs stringByAppendingPathComponent:name]);
    }
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (caches.length) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:caches error:nil]) {
            removed += XYCLRemoveItem(fm, [caches stringByAppendingPathComponent:name]);
        }
    }
    return [NSString stringWithFormat:@"%lu 个文件", (unsigned long)removed];
}

#pragma mark - Files

- (NSString *)listDirectoryJSON:(NSString *)path extension:(NSString *)extension {
    NSString *resolved = XYCLResolvedPath(path);
    NSString *relative = XYCLRelativePath(resolved);
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:resolved isDirectory:&isDirectory] || !isDirectory) {
        return XYCLJSONString(@{@"ok": @NO, @"err": @"目录不存在", @"path": relative, @"parent": @"", @"dirs": @[], @"files": @[]}) ?: @"{}";
    }
    NSMutableArray *dirs = [NSMutableArray array];
    NSMutableArray *files = [NSMutableArray array];
    NSString *wantedExtension = [extension isKindOfClass:NSString.class] ? extension.lowercaseString : @"";
    for (NSString *name in [fm contentsOfDirectoryAtPath:resolved error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString *full = [resolved stringByAppendingPathComponent:name];
        BOOL childDirectory = NO;
        if (![fm fileExistsAtPath:full isDirectory:&childDirectory]) continue;
        if (childDirectory) [dirs addObject:name];
        else if (wantedExtension.length == 0 || [name.pathExtension.lowercaseString isEqualToString:wantedExtension]) [files addObject:name];
    }
    [dirs sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [files sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    NSString *parent = @"";
    if (relative.length > 0) {
        NSString *candidate = relative.stringByDeletingLastPathComponent;
        if (candidate.length > 0 && ![candidate isEqualToString:@"."] && ![candidate isEqualToString:@"/"]) parent = candidate;
    }
    NSDictionary *result = @{@"ok": @YES, @"path": relative, @"parent": parent, @"dirs": dirs, @"files": files};
    return XYCLJSONString(result) ?: @"{}";
}

- (NSString *)listDirectoryExJSON:(NSString *)path kind:(NSString *)kind {
    NSString *resolved = XYCLResolvedPath(path);
    NSString *relative = XYCLRelativePath(resolved);
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:resolved isDirectory:&isDirectory] || !isDirectory) {
        return XYCLJSONString(@{@"ok": @NO, @"err": @"目录不存在", @"path": relative, @"parent": @"", @"dirs": @[], @"files": @[]}) ?: @"{}";
    }
    NSString *k = [kind isKindOfClass:NSString.class] ? kind.lowercaseString : @"";
    NSMutableArray *dirs = [NSMutableArray array];
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:resolved error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString *full = [resolved stringByAppendingPathComponent:name];
        BOOL childDirectory = NO;
        if (![fm fileExistsAtPath:full isDirectory:&childDirectory]) continue;
        if (childDirectory) {
            [dirs addObject:name];
            continue;
        }
        NSString *ext = name.pathExtension.lowercaseString;
        BOOL allowed = NO;
        if ([k isEqualToString:@"skin"]) {
            allowed = [ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"webp"];
        } else if ([k isEqualToString:@"layout"]) {
            allowed = [ext isEqualToString:@"json"];
        } else {
            allowed = [ext isEqualToString:@"hmod"];
        }
        if (allowed) [files addObject:name];
    }
    [dirs sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [files sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    NSString *parent = @"";
    if (relative.length > 0) {
        NSString *candidate = relative.stringByDeletingLastPathComponent;
        if (candidate.length > 0 && ![candidate isEqualToString:@"."] && ![candidate isEqualToString:@"/"]) parent = candidate;
    }
    return XYCLJSONString(@{@"ok": @YES, @"path": relative, @"parent": parent, @"dirs": dirs, @"files": files}) ?: @"{}";
}

- (NSString *)listSkinsJSON {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [XYCLDocsPath() stringByAppendingPathComponent:@"skins"];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        if ([name hasPrefix:@"."] || ![name.pathExtension.lowercaseString isEqualToString:@"png"]) continue;
        NSDictionary *attrs = [fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
        [files addObject:@{@"name": name, @"size": attrs[NSFileSize] ?: @0}];
    }
    [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    return XYCLJSONString(@{@"ok": @YES, @"path": @"XYCL启动器/skins", @"files": files}) ?: @"{}";
}

- (NSString *)importSkinAtPath:(NSString *)rawPath {
    NSString *text = [rawPath isKindOfClass:NSString.class] ? rawPath : @"";
    if (text.length == 0) return @"源文件为空";
    NSString *name = nil;
    NSString *error = nil;
    if ([self copySkinFromPath:XYCLResolvedPath(text) fileName:&name error:&error]) return name;
    return error ?: @"导入失败";
}

- (BOOL)copySkinFromPath:(NSString *)source fileName:(NSString **)outName error:(NSString **)outError {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (source.length == 0 || ![fm fileExistsAtPath:source isDirectory:&isDirectory] || isDirectory) {
        if (outError) *outError = @"找不到这个文件";
        return NO;
    }
    NSString *ext = source.pathExtension.lowercaseString;
    if (!([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"webp"])) {
        if (outError) *outError = @"只支持 png / jpg / webp 图片";
        return NO;
    }
    NSString *dir = [XYCLDocsPath() stringByAppendingPathComponent:@"skins"];
    NSError *error = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
        if (outError) *outError = [NSString stringWithFormat:@"导入失败: %@", error.localizedDescription ?: @"无法创建目录"];
        return NO;
    }
    NSString *name = source.lastPathComponent;
    NSString *dest = [dir stringByAppendingPathComponent:name];
    if (![source isEqualToString:dest]) {
        if ([fm fileExistsAtPath:dest]) [fm removeItemAtPath:dest error:nil];
        NSError *copyError = nil;
        if (![fm copyItemAtPath:source toPath:dest error:&copyError]) {
            if (outError) *outError = [NSString stringWithFormat:@"导入失败: %@", copyError.localizedDescription ?: @"复制失败"];
            return NO;
        }
    }
    if (outName) *outName = name;
    return YES;
}

- (id)deleteSkinNamed:(NSString *)name {
    if (![name isKindOfClass:NSString.class] || name.length == 0) return @NO;
    if ([name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@".."]) return @NO;
    NSString *dir = [XYCLDocsPath() stringByAppendingPathComponent:@"skins"];
    return @([[NSFileManager defaultManager] removeItemAtPath:[dir stringByAppendingPathComponent:name] error:nil]);
}

#pragma mark - Launch

- (void)performLaunch {
    if (NCLRHardwareGameActive) return;
    XYCLAUTH *auth = [XYCLAUTH shared];
    __block NSDictionary *account = auth.selectedAccount;
    if (![account isKindOfClass:NSDictionary.class]) {
        [self hidePreparation];
        [self alertTitle:@"请先选择账户" message:@"请先在首页创建或选择一个游戏账户。"];
        return;
    }
    NSString *type = account[@"type"] ?: @"";
    BOOL microsoft = [type isEqualToString:@"msa"];
    BOOL offline = [type isEqualToString:@"offline"];
    NSString *token = offline ? nil : NCLRReadAccountSecret(account[@"key"]);
    if (microsoft && (!token.length || NCLRTokenExpired(token))) {
        [self showPreparationMessage:@"正在续期 Microsoft 登录…"];
        __weak XYCLBridge *weakSelf = self;
        [auth refreshAccount:account completion:^(NSDictionary *renewed, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                XYCLBridge *strongSelf = weakSelf;
                if (!strongSelf) return;
                if (error || !renewed) {
                    [strongSelf hidePreparation];
                    [strongSelf alertTitle:@"登录续期失败" message:error.localizedDescription ?: @"请重新登录 Microsoft 账户。"];
                    return;
                }
                if (![auth.selectedAccount[@"key"] isEqual:account[@"key"]]) return;
                account = renewed;
                if ([auth.uuid isEqual:account[@"uuid"]]) [auth loadMicrosoftAccount:account];
                [strongSelf performLaunch];
            });
        }];
        return;
    }

    NSString *resources = [XYCLDocsPath() stringByAppendingPathComponent:@"horizon-client/26.3"];
    NSFileManager *files = [NSFileManager defaultManager];
    NSArray<NSString *> *required = @[@"horizon-resources.json", @"assets/minecraft/sounds.json", @"assets/minecraft/sounds"];
    BOOL assetsReady = YES;
    for (NSString *relative in required) {
        if (![files fileExistsAtPath:[resources stringByAppendingPathComponent:relative]]) { assetsReady = NO; break; }
    }
    if (!assetsReady) {
        if ([NCLRResourcePreparer shared].preparing) {
            [self showPreparationMessage:@"正在准备游戏资源…"];
            return;
        }
        [self showPreparationMessage:@"正在准备游戏资源…"];
        __weak XYCLBridge *weakSelf = self;
        [[NCLRResourcePreparer shared] prepareWithProgress:^(NSString *line) {
            [weakSelf showPreparationMessage:line.length ? line : @"正在准备游戏资源…"];
        } completion:^(NSString *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                XYCLBridge *strongSelf = weakSelf;
                if (!strongSelf) return;
                if (error.length) {
                    [strongSelf hidePreparation];
                    [strongSelf alertTitle:@"资源准备失败" message:error];
                    return;
                }
                [strongSelf performLaunch];
            });
        }];
        return;
    }
    [self hidePreparation];

    XYCLControlsApplyActiveLayout();
    NSString *touchController = NCLRActiveTouchController();
    NSError *touchError = nil;
    BOOL touchReady = YES;
    if ([touchController isEqualToString:@"touchpad"]) {
        touchReady = [NCLRReadTouchpadProfile() prepareForGameWithError:&touchError];
    } else {
        touchReady = [NCLRKeymap.shared saveWithError:&touchError];
    }
    if (!touchReady) {
        [self alertTitle:@"触控配置失败" message:touchError.localizedDescription ?: @"无法保存触控布局。"];
        return;
    }
    NSString *game = XYCLDocsPath();
    NCLRCreateDirectory(game);
    NCLRWriteWasmMemoryCap(NCLRWasmMemoryMib());
    NSString *sessionPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nclr-session.json"];
    setenv("HORIZON_HOME", game.UTF8String, 1);
    setenv("HORIZON_IOS_TOUCH_CONTROLLER", touchController.UTF8String, 1);
    unsetenv("HORIZON_OFFLINE_SKIN");
    unsetenv("HORIZON_OFFLINE_CAPE");
    unsetenv("HORIZON_OFFLINE_SKIN_MODEL");
    if (offline) {
        unsetenv("HORIZON_SESSION_FILE");
        [files removeItemAtPath:sessionPath error:nil];
        setenv("HORIZON_PLAYER_NAME", [(NSString *)account[@"name"] UTF8String], 1);
        NSString *skinPath = NCLROfflineSkinPath(account);
        if (skinPath.length > 0 && [files fileExistsAtPath:skinPath]) {
            setenv("HORIZON_OFFLINE_SKIN", skinPath.UTF8String, 1);
            setenv("HORIZON_OFFLINE_SKIN_MODEL",
                   [NCLRString(account[@"skin"]) length] && [account[@"slim"] boolValue] ? "slim" : "classic", 1);
        }
        NSString *capePath = NCLRString(account[@"cape"]);
        if (capePath.length > 0 && [files fileExistsAtPath:capePath]) {
            setenv("HORIZON_OFFLINE_CAPE", capePath.UTF8String, 1);
        }
    } else {
        NSMutableDictionary *session = [@{
            @"name": account[@"name"], @"uuid": account[@"uuid"], @"access_token": token, @"user_type": type
        } mutableCopy];
        if (!microsoft) session[@"yggdrasil_api"] = account[@"api"];
        NSData *sessionData = [NSJSONSerialization dataWithJSONObject:session options:0 error:nil];
        if (![sessionData writeToFile:sessionPath options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil] ||
            ![files setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:sessionPath error:nil]) {
            [files removeItemAtPath:sessionPath error:nil];
            [self alertTitle:@"无法启动游戏" message:@"无法建立游戏会话，请检查设备可用空间。"];
            return;
        }
        setenv("HORIZON_SESSION_FILE", sessionPath.UTF8String, 1);
        unsetenv("HORIZON_PLAYER_NAME");
        NSDictionary *appearance = microsoft ? NCLRReadAppearance(account[@"uuid"]) : nil;
        NSString *skinPath = microsoft ? NCLRTextureCache(account[@"uuid"], @"skin.png") : nil;
        NSString *capePath = microsoft ? NCLRTextureCache(account[@"uuid"], @"cape.png") : nil;
        NSDictionary *skin = NCLRActiveTexture(appearance, @"skins");
        if (skin && skinPath && [files fileExistsAtPath:skinPath]) {
            setenv("HORIZON_OFFLINE_SKIN", skinPath.UTF8String, 1);
            BOOL slim = [NCLRString(skin[@"variant"]).lowercaseString isEqualToString:@"slim"];
            setenv("HORIZON_OFFLINE_SKIN_MODEL", slim ? "slim" : "classic", 1);
        }
        if (NCLRActiveTexture(appearance, @"capes") && capePath && [files fileExistsAtPath:capePath]) {
            setenv("HORIZON_OFFLINE_CAPE", capePath.UTF8String, 1);
        }
    }
    NSString *runningPath = [XYCLDocsPath() stringByAppendingPathComponent:@".xy_running"];
    [@"running\n" writeToFile:runningPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    int result = [NCLRGameLaunchCoordinator runFromWindow:self.controller.view.window resources:resources
                                                 gameHome:game sessionPath:sessionPath];
    [[NSFileManager defaultManager] removeItemAtPath:runningPath error:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.controller evalJS:@"window.xyEnsurePage && window.xyEnsurePage('game')"];
    });
    if (result != 0) {
        [self alertTitle:@"启动失败" message:@"引擎未接受启动请求，请重新登录或重新启动应用。"];
    }
}

- (id)launchGame {
    if (NCLRHardwareGameActive) return @NO;
    if ([NCLRResourcePreparer shared].preparing) {
        [self showPreparationMessage:@"正在准备游戏资源…"];
        return @YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self performLaunch];
    });
    return @YES;
}

#pragma mark - Preparation toast and alerts

- (void)showPreparationMessage:(NSString *)message {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self showPreparationMessage:message]; });
        return;
    }
    NSString *text = message.length ? message : @"正在准备游戏资源…";
    NSTimeInterval now = NSDate.date.timeIntervalSinceReferenceDate;
    if ([self.prepToastLastMessage isEqualToString:text] && now - self.prepToastLastTime < 0.25) return;
    self.prepToastLastMessage = text;
    self.prepToastLastTime = now;
    NSString *js = [NSString stringWithFormat:@"window.xyPrepToast && window.xyPrepToast(%@);", XYCLJSArg(text)];
    [self.controller evalJS:js];
}

- (void)hidePreparation {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self hidePreparation]; });
        return;
    }
    self.prepToastLastMessage = nil;
    self.prepToastLastTime = 0;
    [self.controller evalJS:@"window.xyPrepToastClose && window.xyPrepToastClose();"];
}

- (UIViewController *)topPresenter {
    UIWindow *window = self.controller.view.window ?: UIApplication.sharedApplication.windows.firstObject;
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController) controller = controller.presentedViewController;
    return controller;
}

- (void)alertTitle:(NSString *)title message:(NSString *)message {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self alertTitle:title message:message]; });
        return;
    }
    UIViewController *presenter = [self topPresenter];
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Network

- (void)downloadFileURL:(NSString *)urlString filename:(NSString *)filename {
    NSString *name = filename.length ? filename : urlString.lastPathComponent;
    if (name.length == 0) name = @"download.bin";
    NSString *dest = XYCLResolvedPath(name);
    NSError *dirError = nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:dest.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:&dirError];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || !( [url.scheme.lowercaseString isEqualToString:@"http"] || [url.scheme.lowercaseString isEqualToString:@"https"] )) {
        [self notifyDownload:filename success:NO message:@"无效的下载链接"];
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:180];
    NSString *downloadName = filename;
    __weak XYCLBridge *weakSelf = self;
    NSURLSessionDownloadTask *task = [[NSURLSession sharedSession] downloadTaskWithRequest:request completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        BOOL ok = NO;
        NSString *message = @"";
        if (location && !error && (status == 0 || (status >= 200 && status < 300))) {
            [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
            NSError *moveError = nil;
            ok = [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&moveError];
            if (!ok) message = moveError.localizedDescription ?: @"保存文件失败";
        } else {
            message = error.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
        }
        XYCLBridge *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf notifyDownload:downloadName success:ok message:message];
    }];
    [task resume];
}

- (void)notifyDownload:(NSString *)filename success:(BOOL)success message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *js = [NSString stringWithFormat:@"window.onDownloadComplete && window.onDownloadComplete(%@, %@, %@);",
                        XYCLJSArg(filename ?: @""), success ? @"true" : @"false", XYCLJSArg(message ?: @"")];
        [self.controller evalJS:js];
    });
}

- (void)fetchAsyncURL:(NSString *)urlString requestId:(id)requestId {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || !( [url.scheme.lowercaseString isEqualToString:@"http"] || [url.scheme.lowercaseString isEqualToString:@"https"] )) {
        id identifier = requestId ?: @0;
        NSString *js = [NSString stringWithFormat:@"window.__xyFetchDone && window.__xyFetchDone(%@, 0, '');", XYCLJSArg(identifier)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    __weak XYCLBridge *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *text = @"";
        if (data.length && !error) {
            text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] ?: @"";
        }
        XYCLBridge *strongSelf = weakSelf;
        if (!strongSelf) return;
        id identifier = requestId ?: @0;
        NSString *js = [NSString stringWithFormat:@"window.__xyFetchDone && window.__xyFetchDone(%@, %ld, %@);",
                        XYCLJSArg(identifier), (long)status, XYCLJSArg(text ?: @"")];
        dispatch_async(dispatch_get_main_queue(), ^{ [strongSelf.controller evalJS:js]; });
    }] resume];
}

- (NSString *)fetchTextSync:(NSString *)urlString {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || !( [url.scheme.lowercaseString isEqualToString:@"http"] || [url.scheme.lowercaseString isEqualToString:@"https"] )) return @"";
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSString *result = @"";
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (data.length && !error && (status == 0 || (status >= 200 && status < 300))) {
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (text) result = text;
        }
        dispatch_semaphore_signal(semaphore);
    }] resume];
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(18 * NSEC_PER_SEC)));
    return result ?: @"";
}

#pragma mark - Audio and background

- (void)playSoundNamed:(NSString *)name {
    NSString *path = XYCLSoundURL(name);
    if (path.length == 0) return;
    NSError *error = nil;
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:&error];
    if (!player) return;
    self.audioPlayer = player;
    [player play];
}

- (void)storeBackgroundPath:(NSString *)urlPath kind:(NSString *)kind {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (urlPath.length == 0) {
        [defaults removeObjectForKey:@"xy_background_path"];
        [defaults removeObjectForKey:@"xy_background_kind"];
    } else {
        [defaults setObject:urlPath forKey:@"xy_background_path"];
        [defaults setObject:kind.length ? kind : @"img" forKey:@"xy_background_kind"];
    }
}

- (void)pickBackgroundOfKind:(NSString *)kind {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = [self topPresenter];
        if (!presenter) return;
        self.pendingBackgroundKind = kind.length ? kind : @"img";
        self.pendingSkinPick = NO;
        self.pendingControlPick = NO;
        self.pendingShaderPick = NO;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage, UTTypeMovie] asCopy:YES];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [presenter presentViewController:picker animated:YES completion:nil];
    });
}

- (void)pickSkin {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = [self topPresenter];
        if (!presenter) {
            NSString *js = @"window.onSkinPicked && window.onSkinPicked(false, '无法打开系统文件选择器');";
            [self.controller evalJS:js];
            return;
        }
        self.pendingSkinPick = YES;
        self.pendingBackgroundKind = nil;
        self.pendingControlPick = NO;
        self.pendingShaderPick = NO;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePNG] asCopy:YES];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [presenter presentViewController:picker animated:YES completion:nil];
    });
}

- (void)pickControlLayout {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = [self topPresenter];
        if (!presenter) {
            NSString *js = @"window.xyOnControlLayoutPicked && window.xyOnControlLayoutPicked(false, '无法打开系统文件选择器');";
            [self.controller evalJS:js];
            return;
        }
        self.pendingSkinPick = NO;
        self.pendingBackgroundKind = nil;
        self.pendingControlPick = YES;
        self.pendingShaderPick = NO;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [presenter presentViewController:picker animated:YES completion:nil];
    });
}

- (NSString *)shaderPacksJSON {
    NSString *selected = XYCLReadShaderPackSelection();
    NSArray *items = XYCLScanShaderPacks();
    BOOL found = selected.length == 0;
    for (NSDictionary *item in items) {
        if ([item[@"name"] isEqualToString:selected]) { found = YES; break; }
    }
    if (!found) selected = @"";
    return XYCLJSONString(@{@"ok": @YES, @"selected": selected ?: @"", @"items": items}) ?: @"{}";
}

- (NSString *)setShaderPackNamed:(NSString *)rawName {
    NSString *name = [rawName isKindOfClass:NSString.class] ? [rawName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    if (name.length) {
        BOOL exists = NO;
        for (NSDictionary *item in XYCLScanShaderPacks()) {
            if ([item[@"name"] isEqualToString:name]) { exists = YES; break; }
        }
        if (!exists) {
            return XYCLJSONString(@{@"ok": @NO, @"err": @"找不到这个光影包"}) ?: @"{}";
        }
    }
    if (!XYCLWriteShaderPackSelection(name)) {
        return XYCLJSONString(@{@"ok": @NO, @"err": @"保存光影设置失败"}) ?: @"{}";
    }
    return XYCLJSONString(@{@"ok": @YES, @"selected": name ?: @""}) ?: @"{}";
}

- (NSString *)deleteShaderPackNamed:(NSString *)rawName {
    NSString *name = [rawName isKindOfClass:NSString.class] ? rawName : @"";
    if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."] ||
        [name containsString:@"/"] || [name containsString:@"\\"] || ![name isEqualToString:name.lastPathComponent]) {
        return XYCLJSONString(@{@"ok": @NO, @"err": @"光影包名称无效"}) ?: @"{}";
    }
    NSString *path = [XYCLShaderPacksDirectory() stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        return XYCLJSONString(@{@"ok": @NO, @"err": @"找不到这个光影包"}) ?: @"{}";
    }
    NSError *error = nil;
    if (![NSFileManager.defaultManager removeItemAtPath:path error:&error]) {
        return XYCLJSONString(@{@"ok": @NO, @"err": error.localizedDescription ?: @"删除光影包失败"}) ?: @"{}";
    }
    if ([XYCLReadShaderPackSelection() isEqualToString:name]) XYCLWriteShaderPackSelection(@"");
    return XYCLJSONString(@{@"ok": @YES, @"selected": @""}) ?: @"{}";
}

- (BOOL)copyShaderPackFromPath:(NSString *)sourcePath fileName:(NSString **)outName error:(NSString **)outError {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDir = NO;
    if (!sourcePath.length || ![fm fileExistsAtPath:sourcePath isDirectory:&isDir] || isDir) {
        if (outError) *outError = @"找不到这个文件";
        return NO;
    }
    NSString *name = sourcePath.lastPathComponent;
    NSString *ext = name.pathExtension.lowercaseString;
    if (!([ext isEqualToString:@"zip"] || [ext isEqualToString:@"hshader"])) {
        if (outError) *outError = @"只支持 .zip 或 .hshader 光影包";
        return NO;
    }
    if ([ext isEqualToString:@"zip"]) {
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:sourcePath];
        NSData *head = [handle readDataOfLength:2];
        [handle closeFile];
        const unsigned char *bytes = head.bytes;
        if (head.length < 2 || !(bytes[0] == 'P' && bytes[1] == 'K')) {
            if (outError) *outError = @"不是有效的 .zip 光影包";
            return NO;
        }
    }
    NSString *root = XYCLShaderPacksDirectory();
    NSError *error = nil;
    if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&error]) {
        if (outError) *outError = error.localizedDescription ?: @"无法创建光影包目录";
        return NO;
    }
    NSString *target = [root stringByAppendingPathComponent:name];
    if ([fm fileExistsAtPath:target]) {
        if (outError) *outError = [NSString stringWithFormat:@"已存在同名光影包：%@", name];
        return NO;
    }
    if (![fm copyItemAtPath:sourcePath toPath:target error:&error]) {
        if (outError) *outError = error.localizedDescription ?: @"复制光影包失败";
        return NO;
    }
    if (outName) *outName = name;
    return YES;
}

- (void)pickShaderPack {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = [self topPresenter];
        if (!presenter) {
            NSString *js = @"window.xyOnShaderPicked && window.xyOnShaderPicked(false, '无法打开系统文件选择器', '');";
            [self.controller evalJS:js];
            return;
        }
        self.pendingSkinPick = NO;
        self.pendingControlPick = NO;
        self.pendingBackgroundKind = nil;
        self.pendingShaderPick = YES;
        UTType *hshader = [UTType typeWithFilenameExtension:@"hshader"] ?: UTTypeData;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeZIP, hshader] asCopy:YES];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [presenter presentViewController:picker animated:YES completion:nil];
    });
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (self.pendingShaderPick) {
        self.pendingShaderPick = NO;
        NSURL *source = urls.firstObject;
        NSString *name = nil;
        NSString *error = nil;
        BOOL ok = source ? [self copyShaderPackFromPath:source.path fileName:&name error:&error] : NO;
        if (!source) error = @"找不到这个文件";
        NSString *message = ok ? @"" : (error ?: @"导入失败");
        NSString *js = [NSString stringWithFormat:@"window.xyOnShaderPicked && window.xyOnShaderPicked(%@, %@, %@);", ok ? @"true" : @"false", XYCLJSArg(message), XYCLJSArg(name ?: @"")];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    if (self.pendingControlPick) {
        self.pendingControlPick = NO;
        NSURL *source = urls.firstObject;
        BOOL ok = source ? XYCLControlsImportLayoutFromPath(source.path) : NO;
        NSString *message = ok ? @"" : @"导入失败：不是有效的键位布局";
        NSString *js = [NSString stringWithFormat:@"window.xyOnControlLayoutPicked && window.xyOnControlLayoutPicked(%@, %@);", ok ? @"true" : @"false", XYCLJSArg(message)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    if (self.pendingSkinPick) {
        self.pendingSkinPick = NO;
        NSURL *source = urls.firstObject;
        NSString *name = nil;
        NSString *error = nil;
        BOOL ok = source ? [self copySkinFromPath:source.path fileName:&name error:&error] : NO;
        if (!source) error = @"找不到这个文件";
        NSString *value = ok ? (name ?: @"") : (error ?: @"导入失败");
        NSString *js = [NSString stringWithFormat:@"window.onSkinPicked && window.onSkinPicked(%@, %@);", ok ? @"true" : @"false", XYCLJSArg(value)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    NSURL *source = urls.firstObject;
    if (!source) return;
    NSString *targetDir = [XYCLDocsPath() stringByAppendingPathComponent:@"xyweb"];
    [[NSFileManager defaultManager] createDirectoryAtPath:targetDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *extension = source.pathExtension.length ? source.pathExtension.lowercaseString : @"jpg";
    NSString *targetPath = [targetDir stringByAppendingPathComponent:[NSString stringWithFormat:@"background.%@", extension]];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:targetPath error:nil];
    NSError *error = nil;
    if (![fm copyItemAtPath:source.path toPath:targetPath error:&error]) {
        [self alertTitle:@"选择背景失败" message:error.localizedDescription ?: @"无法复制背景文件"];
        return;
    }
    NSString *kind = self.pendingBackgroundKind.length ? self.pendingBackgroundKind : @"img";
    NSString *urlPath = [[NSURL fileURLWithPath:targetPath] absoluteString] ?: @"";
    [self storeBackgroundPath:urlPath kind:kind];
    NSString *js = [NSString stringWithFormat:@"window.onBackgroundPicked && window.onBackgroundPicked(%@, %@);", XYCLJSArg(kind), XYCLJSArg(urlPath)];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    self.pendingBackgroundKind = nil;
    if (self.pendingShaderPick) {
        self.pendingShaderPick = NO;
        NSString *js = @"window.xyOnShaderPicked && window.xyOnShaderPicked(false, '', '');";
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    if (self.pendingControlPick) {
        self.pendingControlPick = NO;
        NSString *js = @"window.xyOnControlLayoutPicked && window.xyOnControlLayoutPicked(false, '');";
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return;
    }
    if (!self.pendingSkinPick) return;
    self.pendingSkinPick = NO;
    NSString *js = @"window.onSkinPicked && window.onSkinPicked(false, '');";
    dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
}

#pragma mark - Rust loader install / controls editor

- (void)notifyLoaderProgress:(id)seq percent:(NSInteger)percent label:(NSString *)label {
    NSString *js = [NSString stringWithFormat:@"window.onLoaderProgress && window.onLoaderProgress(%@, %ld, %@);",
                    XYCLJSArg(seq ?: @0), (long)percent, XYCLJSArg(label ?: @"")];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
}

- (void)notifyLoaderInstalled:(id)seq ok:(BOOL)ok message:(NSString *)message {
    NSString *js = [NSString stringWithFormat:@"window.onLoaderInstalled && window.onLoaderInstalled(%@, %@, %@);",
                    XYCLJSArg(seq ?: @0), ok ? @"true" : @"false", XYCLJSArg(message ?: @"")];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
}

- (void)installLoader:(NSString *)loader mc:(NSString *)mc seq:(id)seq {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self installLoader:loader mc:mc seq:seq]; });
        return;
    }
    if (![loader isEqualToString:@"horizon"]) {
        [self notifyLoaderInstalled:seq ok:NO message:@"当前仅支持 Rust重写"];
        return;
    }
    if (![mc isEqualToString:@"26.3"]) {
        [self notifyLoaderInstalled:seq ok:NO message:@"Rust重写当前只支持 Minecraft 26.3"];
        return;
    }
    NCLRResourcePreparer *preparer = [NCLRResourcePreparer shared];
    if (self.rustInstalling || preparer.preparing) {
        [self notifyLoaderInstalled:seq ok:NO message:@"游戏资源正在准备中，请稍候"];
        return;
    }
    self.rustInstalling = YES;
    NSString *tracePath = [XYCLDocsPath() stringByAppendingPathComponent:@".xy_exit_trace"];
    [NSFileManager.defaultManager removeItemAtPath:tracePath error:nil];
    __weak XYCLBridge *weakSelf = self;
    [preparer prepareWithProgress:^(NSString *line) {
        double value = NCLRResourcePreparer.shared.progressValue;
        NSInteger percent = (NSInteger)llround(fmax(0.0, fmin(1.0, value)) * 100.0);
        [weakSelf notifyLoaderProgress:seq percent:percent label:line ?: @"准备游戏资源"];
    } completion:^(NSString *error) {
        XYCLBridge *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.rustInstalling = NO;
        if (error.length) {
            NSString *trace = [NSString stringWithFormat:@"code=1\nerror=%@\n", error];
            [trace writeToFile:tracePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            [strongSelf notifyLoaderInstalled:seq ok:NO message:error];
            return;
        }
        XYCLStore *store = [XYCLStore shared];
        XYCLVersion *target = nil;
        for (XYCLVersion *item in store.versions) {
            if ([item isKindOfClass:XYCLVersion.class] && [item.gameVersion isEqualToString:@"26.3"]) { target = item; break; }
        }
        if (!target) target = [store addVersionNamed:@"Minecraft 26.3" game:@"26.3" loader:@"Rust重写"];
        if (target) [store selectVersion:target];
        [@"code=0\n" writeToFile:tracePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [strongSelf notifyLoaderProgress:seq percent:100 label:@"资源准备完成"];
        [strongSelf notifyLoaderInstalled:seq ok:YES message:@"ok"];
    }];
}

- (void)openControlsEditor {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.controller evalJS:@"window.xyOpenControlEditor && window.xyOpenControlEditor();"];
    });
}

#pragma mark - Dispatch

- (id)call:(NSString *)method args:(NSArray *)args {
    if (![method isKindOfClass:NSString.class]) return nil;
    NSArray *arguments = [args isKindOfClass:NSArray.class] ? args : @[];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    XYCLStore *store = [XYCLStore shared];

    if ([method isEqualToString:@"__storage_load"]) {
        NSDictionary *storage = [defaults dictionaryForKey:@"XYCLWebStorage"];
        return [storage isKindOfClass:NSDictionary.class] ? storage : @{};
    }
    if ([method isEqualToString:@"__storage_set"]) {
        NSString *key = XYCLStringArg(arguments, 0);
        NSString *value = XYCLStringArg(arguments, 1);
        if (key.length) {
            NSMutableDictionary *storage = [[defaults dictionaryForKey:@"XYCLWebStorage"] mutableCopy] ?: [NSMutableDictionary dictionary];
            storage[key] = value;
            [defaults setObject:storage forKey:@"XYCLWebStorage"];
        }
        return @YES;
    }
    if ([method isEqualToString:@"__storage_del"]) {
        NSString *key = XYCLStringArg(arguments, 0);
        if (key.length) {
            NSMutableDictionary *storage = [[defaults dictionaryForKey:@"XYCLWebStorage"] mutableCopy] ?: [NSMutableDictionary dictionary];
            [storage removeObjectForKey:key];
            [defaults setObject:storage forKey:@"XYCLWebStorage"];
        }
        return @YES;
    }
    if ([method isEqualToString:@"__storage_clear"]) {
        [defaults removeObjectForKey:@"XYCLWebStorage"];
        return @YES;
    }

    if ([method isEqualToString:@"listAccounts"]) return [self accountsJSON];
    if ([method isEqualToString:@"createAccount"]) return XYCLJSONString([self createAccountNamed:XYCLStringArg(arguments, 0)]) ?: @"{}";
    if ([method isEqualToString:@"selectAccount"]) return [self selectAccountNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"deleteAccount"]) return [self deleteAccountNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"microsoftLogin"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *clientId = store.clientId.length ? store.clientId : kNCLRDefaultClientID;
            __weak XYCLBridge *weakSelf = self;
            [[XYCLAUTH shared] startWithBrowserClientId:clientId presenter:self.controller completion:^(NSString *token, NSString *name, NSString *error) {
                XYCLBridge *strongSelf = weakSelf;
                if (!strongSelf) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (error.length) [strongSelf alertTitle:@"登录失败" message:error];
                    else [strongSelf.controller evalJS:@"if (window.loadAccount) loadAccount();"];
                });
            }];
        });
        return nil;
    }

    if ([method isEqualToString:@"getInstalledVersions"]) return [self installedVersionsJSON];
    if ([method isEqualToString:@"setCurrentVersion"]) return [self selectVersionNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"deleteVersion"]) return [self deleteVersionNamed:XYCLStringArg(arguments, 0)];

    if ([method isEqualToString:@"listMods"]) return [self modsJSON];
    if ([method isEqualToString:@"getModsDir"]) return store.modsDirectory ?: @"";
    if ([method isEqualToString:@"setModEnabled"]) {
        [store reloadMods];
        XYCLMod *mod = [self modNamed:XYCLStringArg(arguments, 0)];
        if (!mod) return @NO;
        [store setMod:mod enabled:XYCLBoolArg(arguments, 1)];
        return @YES;
    }
    if ([method isEqualToString:@"deleteMod"]) {
        [store reloadMods];
        XYCLMod *mod = [self modNamed:XYCLStringArg(arguments, 0)];
        if (!mod) return @NO;
        [store deleteMod:mod];
        return @YES;
    }
    if ([method isEqualToString:@"importModPath"]) {
        NSString *path = XYCLResolvedPath(XYCLStringArg(arguments, 0));
        NSString *error = nil;
        BOOL ok = [store importModAtURL:[NSURL fileURLWithPath:path] error:&error];
        if (ok) return @YES;
        return @{@"ok": @NO, @"err": error ?: @"导入失败"};
    }
    if ([method isEqualToString:@"importMod"]) return @YES;
    if ([method isEqualToString:@"getModGameVersion"]) return @"26.3";
    if ([method isEqualToString:@"isLoaderInstalling"]) return @(self.rustInstalling);
    if ([method isEqualToString:@"installLoader"]) {
        [self installLoader:XYCLStringArg(arguments, 0) mc:XYCLStringArg(arguments, 1) seq:XYCLArg(arguments, 3)];
        return nil;
    }
    if ([method isEqualToString:@"openControlsEditor"]) {
        [self openControlsEditor];
        return nil;
    }
    if ([method isEqualToString:@"getControlLayout"]) {
        NSString *name = XYCLStringArg(arguments, 0);
        return XYCLControlsStateJSON(name.length ? name : nil) ?: @"{}";
    }
    if ([method isEqualToString:@"useControlLayout"]) {
        return XYCLControlsSelectLayout(XYCLStringArg(arguments, 0)) ?: @"{}";
    }
    if ([method isEqualToString:@"saveControlLayout"]) {
        return XYCLControlsSaveLayoutPayload(XYCLStringArg(arguments, 0)) ?: @"{}";
    }
    if ([method isEqualToString:@"deleteControlLayout"]) {
        return XYCLControlsDeleteLayout(XYCLStringArg(arguments, 0)) ?: @"{}";
    }
    if ([method isEqualToString:@"pickControlLayout"]) {
        [self pickControlLayout];
        return nil;
    }
    if ([method isEqualToString:@"resetControlLayout"]) {
        dispatch_async(dispatch_get_main_queue(), ^{ XYCLControlsResetToDefault(); });
        return @YES;
    }
    if ([method isEqualToString:@"exportControls"]) {
        if (NSThread.isMainThread) return @(XYCLControlsExportActiveLayout());
        __block BOOL exported = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{ exported = XYCLControlsExportActiveLayout(); });
        return @(exported);
    }
    if ([method isEqualToString:@"importControlPath"]) {
        return @(XYCLControlsImportLayoutFromPath(XYCLStringArg(arguments, 0)));
    }
    if ([method isEqualToString:@"listShaderPacks"]) return [self shaderPacksJSON];
    if ([method isEqualToString:@"setShaderPack"]) return [self setShaderPackNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"deleteShaderPack"]) return [self deleteShaderPackNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"pickShaderPack"]) {
        [self pickShaderPack];
        return nil;
    }
    if ([method isEqualToString:@"getModVersions"]) {
        id seq = XYCLArg(arguments, 2);
        NSString *loader = XYCLStringArg(arguments, 1);
        NSString *js = [NSString stringWithFormat:@"window.onModVersions && window.onModVersions(%@, %@, []);", XYCLJSArg(seq ?: @0), XYCLJSArg(loader)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"getModDeps"]) {
        id seq = XYCLArg(arguments, 3);
        NSString *js = [NSString stringWithFormat:@"window.onModDeps && window.onModDeps(%@, []);", XYCLJSArg(seq ?: @0)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"getLoaderVersions"]) {
        id seq = XYCLArg(arguments, 2);
        NSString *loader = XYCLStringArg(arguments, 1);
        NSString *js = [NSString stringWithFormat:@"window.onLoaderVersions && window.onLoaderVersions(%@, %@, []);", XYCLJSArg(seq ?: @0), XYCLJSArg(loader)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"searchMods"]) {
        NSString *error = nil;
        NSDictionary *response = XYCLModCatalogResponse(XYCLStringArg(arguments, 0), XYCLStringArg(arguments, 1), &error);
        if (!response) response = @{@"ok": @NO, @"err": error ?: @"内容仓库暂时无法访问", @"hits": @[], @"catalog": @YES};
        return XYCLJSONString(response) ?: @"{}";
    }
    if ([method isEqualToString:@"searchModsAsync"]) {
        NSString *query = XYCLStringArg(arguments, 0);
        NSString *category = XYCLStringArg(arguments, 1);
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *error = nil;
            NSDictionary *response = XYCLModCatalogResponse(query, category, &error);
            if (!response) response = @{@"ok": @NO, @"err": error ?: @"内容仓库暂时无法访问", @"hits": @[], @"catalog": @YES};
            NSString *json = XYCLJSONString(response) ?: @"{}";
            NSString *js = [NSString stringWithFormat:@"window.onModSearchResult && window.onModSearchResult(%@);", XYCLJSArg(json)];
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.controller evalJS:js]; });
        });
        return nil;
    }
    if ([method isEqualToString:@"catalogDownload"]) {
        [self catalogDownloadMod:XYCLStringArg(arguments, 0) title:XYCLStringArg(arguments, 1)];
        return nil;
    }
    if ([method isEqualToString:@"cancelModCheck"] ||
        [method isEqualToString:@"installModWith"] || [method isEqualToString:@"installModWithType"] ||
        [method isEqualToString:@"installModFromModrinth"] || [method isEqualToString:@"requestAllFiles"] ||
        [method isEqualToString:@"stopRoom"] || [method isEqualToString:@"updateDownload"]) {
        return nil;
    }
    if ([method isEqualToString:@"checkModConflicts"]) {
        return XYCLJSONString(@{@"ok": @YES, @"conflicts": @[], @"missing": @[], @"cancelled": @NO}) ?: @"{}";
    }

    if ([method isEqualToString:@"launchGame"]) return [self launchGame];

    if ([method isEqualToString:@"getSettings"]) {
        id isolateValue = [defaults objectForKey:@"versionIsolation"];
        BOOL isolate = isolateValue ? [defaults boolForKey:@"versionIsolation"] : YES;
        return XYCLJSONString(@{
            @"jvmArgs": [defaults stringForKey:@"javaArgs"] ?: @"",
            @"source": [defaults stringForKey:@"downloadSource"] ?: @"auto",
            @"isolate": @(isolate),
            @"lang": [defaults stringForKey:@"langMode"] ?: @"auto",
            @"dark": [defaults stringForKey:@"darkMode"] ?: @"auto"
        }) ?: @"{}";
    }
    if ([method isEqualToString:@"setJvmArgs"]) {
        [defaults setObject:XYCLStringArg(arguments, 0) forKey:@"javaArgs"];
        return nil;
    }
    if ([method isEqualToString:@"setSource"]) {
        NSString *source = XYCLStringArg(arguments, 0);
        if (![source isEqualToString:@"auto"] && ![source isEqualToString:@"bmclapi"] && ![source isEqualToString:@"official"]) source = @"auto";
        [defaults setObject:source forKey:@"downloadSource"];
        [defaults setBool:![source isEqualToString:@"official"] forKey:kNCLRResourceMirrorKey];
        return nil;
    }
    if ([method isEqualToString:@"setLang"]) {
        [defaults setObject:XYCLStringArg(arguments, 0) forKey:@"langMode"];
        return nil;
    }
    if ([method isEqualToString:@"setDark"]) {
        [defaults setObject:XYCLStringArg(arguments, 0) forKey:@"darkMode"];
        return nil;
    }
    if ([method isEqualToString:@"setIsolate"]) {
        [defaults setBool:XYCLBoolArg(arguments, 0) forKey:@"versionIsolation"];
        return nil;
    }
    if ([method isEqualToString:@"setGameLanguage"]) {
        [defaults setObject:XYCLStringArg(arguments, 0) forKey:@"xy_game_lang"];
        return nil;
    }
    if ([method isEqualToString:@"getDownloadThreads"]) {
        NSInteger value = [defaults integerForKey:@"xy_download_threads"];
        if (value <= 0) value = [defaults integerForKey:kNCLRResourceConcurrencyKey];
        return @(value > 0 ? value : 8);
    }
    if ([method isEqualToString:@"setDownloadThreads"]) {
        NSInteger value = XYCLIntegerArg(arguments, 0);
        if (value < 1) value = 1;
        if (value > 32) value = 32;
        [defaults setInteger:value forKey:@"xy_download_threads"];
        [defaults setInteger:value forKey:kNCLRResourceConcurrencyKey];
        return @(value);
    }
    if ([method isEqualToString:@"getRenderer"]) return @"horizon";
    if ([method isEqualToString:@"setRenderer"]) {
        NSString *renderer = XYCLStringArg(arguments, 0);
        if ([renderer isEqualToString:@"horizon"]) [defaults setObject:renderer forKey:@"renderer"];
        return nil;
    }
    if ([method isEqualToString:@"getRendererOptions"]) {
        return XYCLJSONString(@[@{@"id": @"horizon", @"name": @"Horizon 引擎", @"name_en": @"Horizon Engine"}]) ?: @"[]";
    }
    if ([method isEqualToString:@"getGpuDriver"]) return @"system";
    if ([method isEqualToString:@"setGpuDriver"]) {
        if ([XYCLStringArg(arguments, 0) isEqualToString:@"system"]) [defaults setObject:@"system" forKey:@"xy_gpu_driver"];
        return nil;
    }
    if ([method isEqualToString:@"getGpuDriverOptions"]) {
        return XYCLJSONString(@[@{@"id": @"system", @"name": @"系统驱动（Metal）", @"name_en": @"System Driver (Metal)"}]) ?: @"[]";
    }
    if ([method isEqualToString:@"getMemoryInfo"]) {
        unsigned long long physical = NSProcessInfo.processInfo.physicalMemory;
        long long totalMB = (long long)(physical / (1024ULL * 1024ULL));
        id stored = [defaults objectForKey:kNCLRWasmMemoryMibKey];
        NSInteger current = NCLRWasmMemoryMib();
        return XYCLJSONString(@{
            @"max": @4096, @"min": @512, @"current": @(current), @"total": @(totalMB),
            @"free": @0, @"auto": @(!stored), @"recommended": @2048, @"default": @1024
        }) ?: @"{}";
    }
    if ([method isEqualToString:@"setMemory"]) {
        double value = XYCLDoubleArg(arguments, 0);
        if (value <= 0) {
            [defaults removeObjectForKey:kNCLRWasmMemoryMibKey];
        } else {
            [defaults setInteger:(NSInteger)value forKey:kNCLRWasmMemoryMibKey];
        }
        NCLRWriteWasmMemoryCap(NCLRWasmMemoryMib());
        return nil;
    }
    if ([method isEqualToString:@"isDevModeUnlocked"]) return @([defaults boolForKey:@"xy_dev_mode"]);
    if ([method isEqualToString:@"unlockDevMode"]) {
        [defaults setBool:YES forKey:@"xy_dev_mode"];
        return @YES;
    }
    if ([method isEqualToString:@"lockDevMode"]) {
        [defaults setBool:NO forKey:@"xy_dev_mode"];
        return @YES;
    }
    if ([method isEqualToString:@"getAppVersion"]) {
        NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return version.length ? version : @"0.00.7";
    }
    if ([method isEqualToString:@"getSystemLang"]) {
        NSString *language = NSLocale.preferredLanguages.firstObject ?: @"";
        return [language hasPrefix:@"zh"] ? @"zh" : @"en";
    }
    if ([method isEqualToString:@"isSystemDark"]) {
        return @(self.controller.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    }

    if ([method isEqualToString:@"listDir"]) return [self listDirectoryJSON:XYCLStringArg(arguments, 0) extension:@""];
    if ([method isEqualToString:@"listDirExt"]) return [self listDirectoryJSON:XYCLStringArg(arguments, 0) extension:XYCLStringArg(arguments, 1)];
    if ([method isEqualToString:@"listDirEx"]) return [self listDirectoryExJSON:XYCLStringArg(arguments, 0) kind:XYCLStringArg(arguments, 1)];
    if ([method isEqualToString:@"listVersionDir"]) return [self listDirectoryJSON:XYCLStringArg(arguments, 0) extension:@""];
    if ([method isEqualToString:@"fileExists"]) {
        return @([[NSFileManager defaultManager] fileExistsAtPath:XYCLResolvedPath(XYCLStringArg(arguments, 0))]);
    }
    if ([method isEqualToString:@"fileSize"]) {
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:XYCLResolvedPath(XYCLStringArg(arguments, 0)) error:nil];
        return attrs ? @([attrs[NSFileSize] unsignedLongLongValue]) : @(-1);
    }
    if ([method isEqualToString:@"deleteFile"]) {
        NSString *path = XYCLResolvedPath(XYCLStringArg(arguments, 0));
        if (![path length] || [path isEqualToString:XYCLDocsPath()]) return @NO;
        return @([[NSFileManager defaultManager] removeItemAtPath:path error:nil]);
    }
    if ([method isEqualToString:@"readFile"]) {
        NSString *path = XYCLResolvedPath(XYCLStringArg(arguments, 0));
        return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    }
    if ([method isEqualToString:@"saveFile"]) {
        NSString *path = XYCLResolvedPath(XYCLStringArg(arguments, 0));
        NSString *content = XYCLStringArg(arguments, 1);
        NSError *error = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];
        if (error) return @NO;
        return @([content writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]);
    }
    if ([method isEqualToString:@"downloadFile"]) {
        NSString *urlString = XYCLStringArg(arguments, 0);
        NSString *filename = XYCLStringArg(arguments, 1);
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            [self downloadFileURL:urlString filename:filename];
        });
        return nil;
    }
    if ([method isEqualToString:@"fetchText"]) return [self fetchTextSync:XYCLStringArg(arguments, 0)];

    if ([method isEqualToString:@"listLogs"]) return XYCLJSONString([self logEntries]) ?: @"[]";
    if ([method isEqualToString:@"readLog"]) {
        NSString *path = XYCLResolvedPath(XYCLStringArg(arguments, 0));
        return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    }
    if ([method isEqualToString:@"shareLog"]) {
        [self shareLogPath:XYCLStringArg(arguments, 0)];
        return nil;
    }
    if ([method isEqualToString:@"uiLog"]) {
        [self uiLog:XYCLStringArg(arguments, 0)];
        return nil;
    }
    if ([method isEqualToString:@"clearCache"]) return [self clearCache];
    if ([method isEqualToString:@"hideKeyboard"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.controller.view endEditing:YES];
            [UIApplication.sharedApplication sendAction:@selector(resignFirstResponder) to:nil from:nil forEvent:nil];
        });
        return nil;
    }
    if ([method isEqualToString:@"copyText"]) {
        [UIPasteboard generalPasteboard].string = XYCLStringArg(arguments, 0);
        return nil;
    }
    if ([method isEqualToString:@"openUrl"]) {
        NSString *text = XYCLStringArg(arguments, 0);
        NSURL *url = [NSURL URLWithString:text];
        if (url) dispatch_async(dispatch_get_main_queue(), ^{ [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil]; });
        return @YES;
    }
    if ([method isEqualToString:@"updateDownload2"]) {
        NSString *text = XYCLStringArg(arguments, 0);
        NSURL *url = [NSURL URLWithString:text];
        if (url) dispatch_async(dispatch_get_main_queue(), ^{ [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil]; });
        return @YES;
    }
    if ([method isEqualToString:@"getLocalIp"]) return XYCLWifiAddress();
    if ([method isEqualToString:@"playSoundFile"]) {
        [self playSoundNamed:XYCLStringArg(arguments, 0)];
        return nil;
    }
    if ([method isEqualToString:@"openSkinFolder"]) return @NO;
    if ([method isEqualToString:@"pickSkin"]) {
        [self pickSkin];
        return nil;
    }
    if ([method isEqualToString:@"listSkins"]) return [self listSkinsJSON];
    if ([method isEqualToString:@"importSkinPath"]) return [self importSkinAtPath:XYCLStringArg(arguments, 0)] ?: @"";
    if ([method isEqualToString:@"deleteSkin"]) return [self deleteSkinNamed:XYCLStringArg(arguments, 0)];
    if ([method isEqualToString:@"xyOldDataInfo"]) {
        return XYCLJSONString(@{@"exists": @NO, @"readable": @NO, @"granted": @YES, @"bytes": @0, @"files": @0, @"saves": @0, @"ownSaves": @0}) ?: @"{}";
    }
    if ([method isEqualToString:@"xyMigrateOldData"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.controller evalJS:@"window.xyMigrateDone && window.xyMigrateDone(false, 'iOS 没有可导入的旧版本数据');"];
        });
        return nil;
    }

    if ([method isEqualToString:@"getBackground"]) {
        NSString *path = [defaults stringForKey:@"xy_background_path"] ?: @"";
        if (path.length == 0) return @"{}";
        NSString *kind = [defaults stringForKey:@"xy_background_kind"] ?: @"img";
        return XYCLJSONString(@{@"path": path, @"kind": kind}) ?: @"{}";
    }
    if ([method isEqualToString:@"clearBackground"]) {
        [self storeBackgroundPath:@"" kind:@""];
        return nil;
    }
    if ([method isEqualToString:@"useBuiltinBackground"]) {
        NSString *name = XYCLStringArg(arguments, 0);
        if (name.length == 0) return nil;
        NSString *path = [XYCLDocsPath() stringByAppendingPathComponent:[NSString stringWithFormat:@"xyweb/bg/%@", name.lastPathComponent]];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return nil;
        NSString *kind = ([name.pathExtension.lowercaseString isEqualToString:@"mp4"] || [name.pathExtension.lowercaseString isEqualToString:@"mov"]) ? @"video" : @"img";
        NSString *urlPath = [[NSURL fileURLWithPath:path] absoluteString] ?: @"";
        [self storeBackgroundPath:urlPath kind:kind];
        NSString *js = [NSString stringWithFormat:@"window.onBackgroundPicked && window.onBackgroundPicked(%@, %@);", XYCLJSArg(kind), XYCLJSArg(urlPath)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"pickBackground"]) {
        [self pickBackgroundOfKind:XYCLStringArg(arguments, 0)];
        return nil;
    }

    if ([method isEqualToString:@"roomStatus"]) {
        return XYCLJSONString(@{@"lan": @"", @"wan": @""}) ?: @"{}";
    }
    if ([method isEqualToString:@"joinRoom"]) {
        NSString *address = XYCLStringArg(arguments, 0);
        if (address.length) [defaults setObject:address forKey:@"xycl.joinAddress"];
        return nil;
    }
    if ([method isEqualToString:@"startRoom"]) {
        NSString *json = XYCLJSONString(@{@"ok": @NO, @"msg": @"iOS 暂不支持开房"}) ?: @"{}";
        NSString *js = [NSString stringWithFormat:@"window.onRoomResult && window.onRoomResult(%@);", XYCLJSArg(json)];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"testPort"]) {
        NSString *host = XYCLStringArg(arguments, 0);
        NSInteger port = XYCLIntegerArg(arguments, 1);
        NSString *js = [NSString stringWithFormat:@"window.onPortTest && window.onPortTest(%@, %ld, false, 'iOS 暂不支持端口检测');", XYCLJSArg(host), (long)port];
        dispatch_async(dispatch_get_main_queue(), ^{ [self.controller evalJS:js]; });
        return nil;
    }
    if ([method isEqualToString:@"hasAllFiles"]) return @YES;
    if ([method isEqualToString:@"getDownloadPath"]) return [XYCLDocsPath() stringByAppendingPathComponent:@"horizon-client/26.3"];
    if ([method isEqualToString:@"showNativeUI"] || [method isEqualToString:@"hideNativeUI"]) return nil;

    if ([method isEqualToString:@"consumeAbnormalExit"]) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *running = [XYCLDocsPath() stringByAppendingPathComponent:@".xy_running"];
        NSString *abnormal = [XYCLDocsPath() stringByAppendingPathComponent:@".xy_abnormal"];
        BOOL flagged = [fm fileExistsAtPath:running] || [fm fileExistsAtPath:abnormal];
        [fm removeItemAtPath:running error:nil];
        [fm removeItemAtPath:abnormal error:nil];
        return flagged ? @"true" : @"";
    }
    if ([method isEqualToString:@"consumeStartupFailure"]) {
        NSString *path = [XYCLDocsPath() stringByAppendingPathComponent:@".xy_startup_failure"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return @"";
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        return text;
    }
    if ([method isEqualToString:@"readExitTrace"]) {
        NSString *text = [NSString stringWithContentsOfFile:[XYCLDocsPath() stringByAppendingPathComponent:@".xy_exit_trace"] encoding:NSUTF8StringEncoding error:nil];
        return text ?: @"";
    }
    return nil;
}

- (void)handleAsyncMessage:(NSDictionary *)body {
    if (![body isKindOfClass:NSDictionary.class]) return;
    NSString *method = body[@"m"];
    NSArray *args = [body[@"a"] isKindOfClass:NSArray.class] ? body[@"a"] : @[];
    if (![method isKindOfClass:NSString.class]) return;
    if ([method isEqualToString:@"__fetchAsync"]) {
        NSString *urlString = XYCLStringArg(args, 0);
        id requestId = XYCLArg(args, 1);
        [self fetchAsyncURL:urlString requestId:requestId];
        return;
    }
    if ([method isEqualToString:@"__storage_set"]) {
        [self call:@"__storage_set" args:args];
        return;
    }
    if ([method isEqualToString:@"__storage_del"]) {
        [self call:@"__storage_del" args:args];
        return;
    }
    if ([method isEqualToString:@"__storage_clear"]) {
        [self call:@"__storage_clear" args:args];
        return;
    }
    [self call:method args:args];
}

@end
