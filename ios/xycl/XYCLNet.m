#import "XYCLNet.h"
#import <CommonCrypto/CommonDigest.h>
#import <UIKit/UIKit.h>
#import <sys/stat.h>
#import <unistd.h>
#import <stdio.h>

static NSString *const kXYCLContentDir = @".xycl-content";
static NSString *const kXYCLRawRoutes = @"https://raw.githubusercontent.com/LTXxiaoyu/xycl-content/main/routes.json";
static NSString *const kXYCLRawIndex = @"https://raw.githubusercontent.com/LTXxiaoyu/xycl-content/main/index.json";
static NSString *const kXYCLDefaultIndex = @"https://ltxxiaoyu.github.io/xycl-content/index.json";

static NSError *XYCLNetError(NSString *message, NSInteger code) {
    return [NSError errorWithDomain:@"XYCLNetErrorDomain" code:code userInfo:@{NSLocalizedDescriptionKey: message ?: @"网络错误"}];
}

static NSString *XYCLNetContentPath(NSString *name) {
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *dir = [docs.firstObject stringByAppendingPathComponent:kXYCLContentDir];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:name];
}

static NSDictionary *XYCLNetDefaultRoutes(void) {
    return @{
        @"schema": @1,
        @"index": kXYCLDefaultIndex,
        @"routes": @{
            @"china": @[@"https://ghfast.top/", @"https://gh-proxy.com/", @"https://hk.gh-proxy.com/", @""],
            @"other": @[@"", @"https://ghfast.top/", @"https://gh-proxy.com/", @"https://hk.gh-proxy.com/"]
        },
        @"ip_probe": @[@"https://api.ip.sb/geoip", @"https://ipinfo.io/json"]
    };
}

static BOOL XYCLNetValidRoutes(NSDictionary *dict) {
    if (![dict isKindOfClass:NSDictionary.class]) return NO;
    if (![dict[@"routes"] isKindOfClass:NSDictionary.class]) return NO;
    return [dict[@"index"] isKindOfClass:NSString.class] && [(NSString *)dict[@"index"] length] > 0;
}

static NSData *XYCLNetFetchData(NSString *urlString, NSTimeInterval timeout, NSError **error) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (error) *error = XYCLNetError(@"地址无效", 1);
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
    [request setValue:@"XYCL-iOS/1.0" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __block NSData *result = nil;
    __block NSError *failure = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *err) {
        if (err) {
            failure = err;
        } else if (![response isKindOfClass:NSHTTPURLResponse.class] || ((NSHTTPURLResponse *)response).statusCode / 100 != 2) {
            NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            failure = XYCLNetError([NSString stringWithFormat:@"服务器返回 %ld", (long)code], (NSInteger)code);
        } else {
            result = data;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout + 4.0) * NSEC_PER_SEC))) != 0) {
        [task cancel];
        failure = XYCLNetError(@"请求超时", NSURLErrorTimedOut);
    }
    if (error) *error = failure;
    return result;
}

static NSDictionary *XYCLNetJSONObject(NSData *data) {
    if (!data.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? obj : nil;
}

static NSDictionary *XYCLNetReadJSONFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    return XYCLNetJSONObject(data);
}

NSDictionary *XYCLNetRoutes(BOOL force, NSError **error) {
    NSString *cachePath = XYCLNetContentPath(@"routes.json");
    NSDictionary *cached = XYCLNetReadJSONFile(cachePath);
    if (!force && XYCLNetValidRoutes(cached)) return cached;
    NSArray *candidates = @[[kXYCLDefaultIndex stringByReplacingOccurrencesOfString:@"/index.json" withString:@"/routes.json"],
                            kXYCLRawRoutes,
                            [@"https://gh-proxy.com/" stringByAppendingString:kXYCLRawRoutes]];
    NSError *lastError = nil;
    for (NSString *url in candidates) {
        NSError *fetchError = nil;
        NSData *data = XYCLNetFetchData(url, 8.0, &fetchError);
        NSDictionary *dict = XYCLNetJSONObject(data);
        if (XYCLNetValidRoutes(dict)) {
            [data writeToFile:cachePath atomically:YES];
            return dict;
        }
        if (fetchError) lastError = fetchError;
    }
    if (XYCLNetValidRoutes(cached)) return cached;
    if (error) *error = lastError;
    return XYCLNetDefaultRoutes();
}

NSDictionary *XYCLNetCatalog(BOOL force, NSError **error) {
    NSString *cachePath = XYCLNetContentPath(@"index.json");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *cached = XYCLNetReadJSONFile(cachePath);
    if (![cached[@"items"] isKindOfClass:NSArray.class]) cached = nil;
    if (!force && cached) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:cachePath error:nil];
        NSDate *modified = attrs[NSFileModificationDate];
        if (modified && -[modified timeIntervalSinceNow] < 600.0) return cached;
    }
    NSDictionary *routes = XYCLNetRoutes(NO, nil);
    NSString *indexURL = [routes[@"index"] isKindOfClass:NSString.class] ? routes[@"index"] : kXYCLDefaultIndex;
    NSArray *candidates = @[indexURL, kXYCLRawIndex, [@"https://gh-proxy.com/" stringByAppendingString:kXYCLRawIndex]];
    NSError *lastError = nil;
    for (NSString *url in candidates) {
        NSError *fetchError = nil;
        NSData *data = XYCLNetFetchData(url, 10.0, &fetchError);
        NSDictionary *dict = XYCLNetJSONObject(data);
        if (dict && [dict[@"items"] isKindOfClass:NSArray.class]) {
            [data writeToFile:cachePath atomically:YES];
            return dict;
        }
        if (fetchError) lastError = fetchError;
    }
    if (cached) return cached;
    if (error) *error = lastError ?: XYCLNetError(@"无法读取模组目录", 2);
    return nil;
}

NSString *XYCLNetRegion(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *saved = [defaults stringForKey:@"xyclRegion"];
    NSTimeInterval savedAt = [defaults doubleForKey:@"xyclRegionAt"];
    if (saved.length && (savedAt <= 0 || CFAbsoluteTimeGetCurrent() - savedAt < 86400.0)) {
        return [saved isEqualToString:@"other"] ? @"other" : @"china";
    }
    NSDictionary *routes = XYCLNetRoutes(NO, nil);
    NSString *region = nil;
    NSArray *probes = [routes[@"ip_probe"] isKindOfClass:NSArray.class] ? routes[@"ip_probe"] : XYCLNetDefaultRoutes()[@"ip_probe"];
    for (id probe in probes) {
        if (![probe isKindOfClass:NSString.class]) continue;
        NSError *probeError = nil;
        NSData *data = XYCLNetFetchData(probe, 4.0, &probeError);
        NSDictionary *dict = XYCLNetJSONObject(data);
        if (!dict) continue;
        id country = dict[@"country_code"] ?: dict[@"country"];
        if (![country isKindOfClass:NSString.class] || ![(NSString *)country length]) continue;
        NSString *value = [(NSString *)country lowercaseString];
        region = ([value isEqualToString:@"cn"] || [value containsString:@"china"]) ? @"china" : @"other";
        break;
    }
    if (!region) region = @"china";
    [defaults setObject:region forKey:@"xyclRegion"];
    [defaults setDouble:CFAbsoluteTimeGetCurrent() forKey:@"xyclRegionAt"];
    return region;
}

NSArray<NSString *> *XYCLNetCandidateURLs(NSString *urlString) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return @[];
    if (![[url.host lowercaseString] isEqualToString:@"github.com"] || ![url.path containsString:@"/releases/download/"]) {
        return @[urlString];
    }
    NSDictionary *routes = XYCLNetRoutes(NO, nil);
    NSString *region = XYCLNetRegion();
    NSDictionary *allRoutes = [routes[@"routes"] isKindOfClass:NSDictionary.class] ? routes[@"routes"] : XYCLNetDefaultRoutes()[@"routes"];
    NSArray *prefixes = [allRoutes[region] isKindOfClass:NSArray.class] ? allRoutes[region] : @[];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id prefixObject in prefixes) {
        if (![prefixObject isKindOfClass:NSString.class]) continue;
        NSString *prefix = prefixObject;
        NSString *candidate = prefix.length ? [prefix stringByAppendingString:urlString] : urlString;
        if (![seen containsObject:candidate]) {
            [seen addObject:candidate];
            [urls addObject:candidate];
        }
    }
    if (![seen containsObject:urlString]) [urls addObject:urlString];
    return urls;
}

NSString *XYCLNetSHA256ForFile(NSString *path) {
    FILE *file = fopen(path.fileSystemRepresentation, "rb");
    if (!file) return nil;
    unsigned char buffer[1 << 20];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    size_t count = 0;
    while ((count = fread(buffer, 1, sizeof(buffer), file)) > 0) {
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    BOOL failed = ferror(file) != 0;
    fclose(file);
    if (failed) return nil;
    CC_SHA256_Final(digest, &context);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static unsigned long long XYCLNetFileSize(NSString *path) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    return [attrs[NSFileSize] unsignedLongLongValue];
}

@interface XYCLNetTransfer : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) dispatch_semaphore_t sem;
@property (nonatomic, assign) unsigned long long expectedSize;
@property (nonatomic, assign) unsigned long long resumeOffset;
@property (nonatomic, assign) unsigned long long received;
@property (nonatomic, assign) unsigned long long total;
@property (nonatomic, assign) unsigned long long modifiedAt;
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, copy) NSString *partPath;
@property (nonatomic, copy) NSString *routeLabel;
@property (nonatomic, copy) void (^progress)(unsigned long long received, unsigned long long total, NSString *route);
@property (nonatomic, copy) BOOL (^cancelled)(void);
@property (nonatomic, strong) NSError *error;
@property (nonatomic, assign) CFAbsoluteTime lastReport;
@end

@implementation XYCLNetTransfer

- (void)startWithRequest:(NSURLRequest *)request {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 20.0;
    config.timeoutIntervalForResource = 21600.0;
    config.HTTPShouldSetCookies = NO;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    self.sem = dispatch_semaphore_create(0);
    self.session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:nil];
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:request];
    [task resume];
}

- (void)finishWithError:(NSError *)error {
    if (self.finished) return;
    self.finished = YES;
    if (error) self.error = error;
    @try { [self.handle closeFile]; } @catch (NSException *exception) {}
    self.handle = nil;
    [self.session invalidateAndCancel];
    dispatch_semaphore_signal(self.sem);
}

- (void)reportProgress {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - self.lastReport < 0.25 && self.received < self.total) return;
    self.lastReport = now;
    if (self.progress) self.progress(self.received, self.total ?: self.expectedSize, self.routeLabel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    self.statusCode = code;
    if (code == 416) {
        if (self.expectedSize > 0 && self.resumeOffset == self.expectedSize) {
            self.received = self.resumeOffset;
            self.total = self.expectedSize;
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:nil];
        } else {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:XYCLNetError(@"服务器拒绝续传请求", 416)];
        }
        return;
    }
    if (code == 206) {
        unsigned long long existing = XYCLNetFileSize(self.partPath);
        if (existing != self.resumeOffset) {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:XYCLNetError(@"续传文件不一致", 206)];
            return;
        }
        @try {
            self.handle = [NSFileHandle fileHandleForWritingAtPath:self.partPath];
            [self.handle seekToEndOfFile];
        } @catch (NSException *exception) {
            self.handle = nil;
        }
        if (!self.handle) {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:XYCLNetError(@"无法写入下载文件", 206)];
            return;
        }
        self.received = self.resumeOffset;
        self.total = self.expectedSize > 0 ? self.expectedSize : self.resumeOffset + (unsigned long long)MAX(response.expectedContentLength, 0LL);
        completionHandler(NSURLSessionResponseAllow);
        return;
    }
    if (code == 200) {
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:self.partPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if (![fm createFileAtPath:self.partPath contents:nil attributes:nil]) {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:XYCLNetError(@"无法创建下载文件", 200)];
            return;
        }
        @try {
            self.handle = [NSFileHandle fileHandleForWritingAtPath:self.partPath];
            [self.handle truncateFileAtOffset:0];
        } @catch (NSException *exception) {
            self.handle = nil;
        }
        if (!self.handle) {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithError:XYCLNetError(@"无法写入下载文件", 200)];
            return;
        }
        self.resumeOffset = 0;
        self.received = 0;
        self.total = self.expectedSize > 0 ? self.expectedSize : (unsigned long long)MAX(response.expectedContentLength, 0LL);
        completionHandler(NSURLSessionResponseAllow);
        return;
    }
    completionHandler(NSURLSessionResponseCancel);
    [self finishWithError:XYCLNetError([NSString stringWithFormat:@"服务器返回 %ld", (long)code], code ?: 1)];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if (self.finished) return;
    if (self.cancelled && self.cancelled()) {
        [self finishWithError:XYCLNetError(@"已取消", NSURLErrorCancelled)];
        return;
    }
    @try {
        [self.handle writeData:data];
    } @catch (NSException *exception) {
        [self finishWithError:XYCLNetError(@"写入下载文件失败", 3)];
        return;
    }
    self.received += data.length;
    if (self.total < self.received) self.total = self.received;
    [self reportProgress];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (self.finished) return;
    if (error) {
        [self finishWithError:error];
        return;
    }
    if (self.cancelled && self.cancelled()) {
        [self finishWithError:XYCLNetError(@"已取消", NSURLErrorCancelled)];
        return;
    }
    if (self.statusCode != 200 && self.statusCode != 206) {
        [self finishWithError:XYCLNetError([NSString stringWithFormat:@"服务器返回 %ld", (long)self.statusCode], self.statusCode ?: 1)];
        return;
    }
    [self reportProgress];
    [self finishWithError:nil];
}

@end

static NSString *XYCLNetRouteLabel(NSString *urlString, NSString *original) {
    if ([urlString isEqualToString:original]) {
        NSURL *url = [NSURL URLWithString:urlString];
        if ([[url.host lowercaseString] isEqualToString:@"github.com"]) return @"GitHub 直连";
        return url.host ?: @"直连";
    }
    NSURL *url = [NSURL URLWithString:urlString];
    return url.host ?: @"加速线路";
}

static BOOL XYCLNetVerifyFile(NSString *path, NSString *sha256, unsigned long long size) {
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return NO;
    if (size > 0 && XYCLNetFileSize(path) != size) return NO;
    if (sha256.length) {
        NSString *actual = XYCLNetSHA256ForFile(path);
        if (![actual isEqualToString:sha256.lowercaseString]) return NO;
    }
    return YES;
}

BOOL XYCLNetDownload(NSString *url, NSString *destination, NSString *sha256, unsigned long long size,
                     void (^progress)(unsigned long long received, unsigned long long total, NSString *route),
                     BOOL (^cancelled)(void), NSError **error) {
    if (!url.length || !destination.length) {
        if (error) *error = XYCLNetError(@"下载地址无效", 1);
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (XYCLNetVerifyFile(destination, sha256, size)) return YES;
    NSString *partPath = [destination stringByAppendingString:@".part"];
    NSArray<NSString *> *candidates = XYCLNetCandidateURLs(url);
    if (!candidates.count) candidates = @[url];
    NSError *lastError = nil;
    for (NSString *candidate in candidates) {
        if (cancelled && cancelled()) {
            lastError = XYCLNetError(@"已取消", NSURLErrorCancelled);
            break;
        }
        unsigned long long existing = XYCLNetFileSize(partPath);
        if (size > 0 && existing > size) {
            [fm removeItemAtPath:partPath error:nil];
            existing = 0;
        }
        if (size > 0 && existing == size) {
            if (XYCLNetVerifyFile(partPath, sha256, size)) {
                [fm removeItemAtPath:destination error:nil];
                if ([fm moveItemAtPath:partPath toPath:destination error:nil]) return YES;
            }
            [fm removeItemAtPath:partPath error:nil];
            existing = 0;
        }
        NSString *label = XYCLNetRouteLabel(candidate, url);
        if (progress) progress(existing, size, label);
        NSURL *candidateURL = [NSURL URLWithString:candidate];
        if (!candidateURL) {
            lastError = XYCLNetError(@"下载地址无效", 1);
            continue;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:candidateURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
        request.HTTPMethod = @"GET";
        [request setValue:@"XYCL-iOS/1.0" forHTTPHeaderField:@"User-Agent"];
        [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
        if (existing > 0) [request setValue:[NSString stringWithFormat:@"bytes=%llu-", existing] forHTTPHeaderField:@"Range"];
        XYCLNetTransfer *transfer = [XYCLNetTransfer new];
        transfer.partPath = partPath;
        transfer.routeLabel = label;
        transfer.expectedSize = size;
        transfer.resumeOffset = existing;
        transfer.progress = progress;
        transfer.cancelled = cancelled;
        [transfer startWithRequest:request];
        dispatch_semaphore_wait(transfer.sem, DISPATCH_TIME_FOREVER);
        if (!transfer.error) {
            if (XYCLNetVerifyFile(partPath, sha256, size)) {
                [fm removeItemAtPath:destination error:nil];
                NSError *moveError = nil;
                if ([fm moveItemAtPath:partPath toPath:destination error:&moveError]) return YES;
                lastError = XYCLNetError([NSString stringWithFormat:@"保存下载文件失败：%@", moveError.localizedDescription ?: @"未知错误"], 4);
            } else {
                [fm removeItemAtPath:partPath error:nil];
                lastError = XYCLNetError([NSString stringWithFormat:@"文件校验失败（%@）", label], 5);
            }
        } else {
            lastError = transfer.error;
        }
        if (cancelled && cancelled()) {
            if (lastError.code != NSURLErrorCancelled) lastError = XYCLNetError(@"已取消", NSURLErrorCancelled);
            break;
        }
    }
    if (error) *error = lastError ?: XYCLNetError(@"下载失败", 6);
    return NO;
}

static unsigned long long XYCLTarNumber(const unsigned char *field, size_t length) {
    if (length && (field[0] & 0x80)) {
        unsigned long long value = 0;
        for (size_t i = 1; i < length; i++) value = (value << 8) | field[i];
        return value;
    }
    char buffer[32];
    size_t count = 0;
    for (size_t i = 0; i < length && count < sizeof(buffer) - 1; i++) {
        unsigned char c = field[i];
        if (c >= '0' && c <= '7') buffer[count++] = (char)c;
        else if (count > 0) break;
    }
    buffer[count] = 0;
    return count ? strtoull(buffer, NULL, 8) : 0;
}

static NSString *XYCLTarField(const unsigned char *field, size_t length) {
    size_t count = 0;
    while (count < length && field[count] != 0) count++;
    if (!count) return @"";
    return [[NSString alloc] initWithBytes:field length:count encoding:NSUTF8StringEncoding] ?: @"";
}

static void XYCLTarParsePax(NSData *data, NSMutableDictionary *values) {
    const char *bytes = data.bytes;
    NSUInteger length = data.length;
    NSUInteger position = 0;
    while (position < length) {
        NSUInteger space = position;
        while (space < length && bytes[space] != ' ') space++;
        if (space >= length) break;
        NSUInteger recordLength = 0;
        for (NSUInteger i = position; i < space; i++) {
            if (bytes[i] < '0' || bytes[i] > '9') { recordLength = 0; break; }
            recordLength = recordLength * 10 + (NSUInteger)(bytes[i] - '0');
        }
        if (!recordLength || position + recordLength > length) break;
        NSUInteger keyStart = space + 1;
        NSUInteger recordEnd = position + recordLength;
        if (recordEnd > keyStart && bytes[recordEnd - 1] == '\n') recordEnd--;
        NSUInteger equals = keyStart;
        while (equals < recordEnd && bytes[equals] != '=') equals++;
        if (equals < recordEnd) {
            NSString *key = [[NSString alloc] initWithBytes:bytes + keyStart length:equals - keyStart encoding:NSUTF8StringEncoding];
            NSString *value = [[NSString alloc] initWithBytes:bytes + equals + 1 length:recordEnd - equals - 1 encoding:NSUTF8StringEncoding];
            if (key.length && value) values[key] = value;
        }
        position += recordLength;
    }
}

static BOOL XYCLTarSafeName(NSString *name) {
    if (!name.length || [name hasPrefix:@"/"]) return NO;
    for (NSString *part in [name componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@".."]) return NO;
    }
    return YES;
}

BOOL XYCLNetExtractTar(NSString *tarPath, NSString *destination, void (^progress)(float value), NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:nil];
    FILE *input = fopen(tarPath.fileSystemRepresentation, "rb");
    if (!input) {
        if (error) *error = XYCLNetError(@"无法打开基础包文件", 1);
        return NO;
    }
    if (fseeko(input, 0, SEEK_END) != 0) {
        fclose(input);
        if (error) *error = XYCLNetError(@"无法读取基础包文件", 1);
        return NO;
    }
    off_t endPosition = ftello(input);
    unsigned long long tarSize = endPosition > 0 ? (unsigned long long)endPosition : 0;
    unsigned long long offset = 0;
    unsigned char header[512];
    NSString *pendingLongName = nil;
    CFAbsoluteTime lastReport = 0;
    NSError *failure = nil;
    char *buffer = malloc(1 << 18);
    if (!buffer) {
        fclose(input);
        if (error) *error = XYCLNetError(@"内存不足", 1);
        return NO;
    }
    while (offset + 512 <= tarSize) {
        if (fseeko(input, (off_t)offset, SEEK_SET) != 0) { failure = XYCLNetError(@"读取基础包失败", 2); break; }
        if (fread(header, 1, 512, input) != 512) { failure = XYCLNetError(@"读取基础包失败", 2); break; }
        BOOL zeroBlock = YES;
        for (int i = 0; i < 512; i++) {
            if (header[i] != 0) { zeroBlock = NO; break; }
        }
        if (zeroBlock) break;
        unsigned long long dataSize = XYCLTarNumber(header + 124, 12);
        unsigned int type = header[156];
        unsigned long long dataOffset = offset + 512;
        if (dataOffset > tarSize) { failure = XYCLNetError(@"基础包已损坏", 2); break; }
        NSMutableDictionary *pax = [NSMutableDictionary dictionary];
        if (type == 'x' || type == 'g') {
            if (dataSize > 0 && dataSize <= (1ULL << 20) && dataOffset + dataSize <= tarSize) {
                NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)dataSize];
                if (fread(data.mutableBytes, 1, (size_t)dataSize, input) == (size_t)dataSize && type == 'x') {
                    XYCLTarParsePax(data, pax);
                }
            }
            offset = dataOffset + ((dataSize + 511) & ~511ULL);
            continue;
        }
        if (type == 'L') {
            if (dataSize > 0 && dataSize <= 8192 && dataOffset + dataSize <= tarSize) {
                NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)dataSize];
                if (fread(data.mutableBytes, 1, (size_t)dataSize, input) == (size_t)dataSize) {
                    const char *bytes = data.bytes;
                    NSUInteger length = data.length;
                    while (length && (bytes[length - 1] == 0 || bytes[length - 1] == '\n')) length--;
                    pendingLongName = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding] ?: @"";
                }
            }
            offset = dataOffset + ((dataSize + 511) & ~511ULL);
            continue;
        }
        NSString *name = XYCLTarField(header, 100);
        NSString *prefix = XYCLTarField(header + 345, 155);
        if (prefix.length) name = [NSString stringWithFormat:@"%@/%@", prefix, name];
        if ([pax[@"path"] isKindOfClass:NSString.class] && [pax[@"path"] length]) name = pax[@"path"];
        if (pendingLongName) {
            name = pendingLongName;
            pendingLongName = nil;
        }
        if ([pax[@"size"] isKindOfClass:NSString.class] && [pax[@"size"] length]) {
            dataSize = strtoull([(NSString *)pax[@"size"] UTF8String], NULL, 10);
        }
        unsigned long long nextOffset = dataOffset + ((dataSize + 511) & ~511ULL);
        if (nextOffset > tarSize && dataSize > 0) { failure = XYCLNetError(@"基础包已损坏", 2); break; }
        if (dataOffset + dataSize > tarSize) { failure = XYCLNetError(@"基础包已损坏", 2); break; }
        while ([name hasPrefix:@"./"]) name = [name substringFromIndex:2];
        if (!XYCLTarSafeName(name)) {
            failure = XYCLNetError(@"基础包包含不安全的路径", 3);
            break;
        }
        NSString *target = [destination stringByAppendingPathComponent:name];
        if (type == '5') {
            [fm createDirectoryAtPath:target withIntermediateDirectories:YES attributes:nil error:nil];
        } else if (type == '0' || type == 0) {
            [fm createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *tempPath = [target stringByAppendingString:@".xtmp"];
            FILE *output = fopen(tempPath.fileSystemRepresentation, "wb");
            if (!output) { failure = XYCLNetError(@"无法写入基础包文件", 4); break; }
            if (fseeko(input, (off_t)dataOffset, SEEK_SET) != 0) { fclose(output); failure = XYCLNetError(@"读取基础包失败", 2); break; }
            unsigned long long remaining = dataSize;
            BOOL writeFailed = NO;
            while (remaining > 0) {
                size_t want = (size_t)MIN(remaining, (unsigned long long)(1 << 18));
                size_t got = fread(buffer, 1, want, input);
                if (got == 0) { writeFailed = YES; break; }
                if (fwrite(buffer, 1, got, output) != got) { writeFailed = YES; break; }
                remaining -= got;
            }
            if (fclose(output) != 0) writeFailed = YES;
            if (writeFailed) {
                unlink(tempPath.fileSystemRepresentation);
                failure = XYCLNetError(@"基础包解压失败", 4);
                break;
            }
            [fm removeItemAtPath:target error:nil];
            if (rename(tempPath.fileSystemRepresentation, target.fileSystemRepresentation) != 0) {
                unlink(tempPath.fileSystemRepresentation);
                failure = XYCLNetError(@"基础包文件写入失败", 4);
                break;
            }
        }
        offset = nextOffset;
        if (progress) {
            float value = tarSize ? (float)((double)MIN(offset, tarSize) / (double)tarSize) : 1.0f;
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - lastReport >= 0.25 || value >= 0.999f) {
                lastReport = now;
                progress(value);
            }
        }
    }
    free(buffer);
    fclose(input);
    if (failure) {
        if (error) *error = failure;
        return NO;
    }
    if (progress) progress(1.0f);
    return YES;
}

BOOL XYCLNetEnsureBasePackage(NSString *cacheDir, void (^progress)(NSString *line, float value),
                              BOOL (^cancelled)(void), NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:cacheDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *catalogError = nil;
    NSDictionary *catalog = XYCLNetCatalog(NO, &catalogError);
    if (!catalog) {
        if (error) *error = catalogError ?: XYCLNetError(@"无法读取内容目录", 1);
        return NO;
    }
    NSDictionary *baseItem = nil;
    for (id item in catalog[@"items"]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *kind = item[@"kind"];
        NSString *version = item[@"version"];
        NSString *identifier = item[@"id"];
        if ([kind isEqualToString:@"base"] && (([version isEqualToString:@"26.3"]) || [identifier isEqualToString:@"minecraft_26_3_base"])) {
            baseItem = item;
            break;
        }
    }
    if (!baseItem) {
        if (error) *error = XYCLNetError(@"内容目录中没有 Minecraft 26.3 基础包", 1);
        return NO;
    }
    NSString *expectedSHA = [baseItem[@"sha256"] isKindOfClass:NSString.class] ? baseItem[@"sha256"] : @"";
    unsigned long long expectedSize = [baseItem[@"size"] isKindOfClass:NSNumber.class] ? [baseItem[@"size"] unsignedLongLongValue] : 0;
    NSString *markerPath = [cacheDir stringByAppendingPathComponent:@".xycl-base-26.3.ok"];
    NSDictionary *marker = XYCLNetReadJSONFile(markerPath);
    NSString *indexPath = [cacheDir stringByAppendingPathComponent:@"index.json"];
    NSString *jarPath = [cacheDir stringByAppendingPathComponent:@"client.jar"];
    NSString *objectsPath = [cacheDir stringByAppendingPathComponent:@"objects"];
    BOOL objectsIsDir = NO;
    BOOL objectsExist = [fm fileExistsAtPath:objectsPath isDirectory:&objectsIsDir] && objectsIsDir;
    if ([marker[@"sha256"] isEqualToString:expectedSHA] && [fm fileExistsAtPath:indexPath] && [fm fileExistsAtPath:jarPath] && objectsExist) {
        if (progress) progress(@"Minecraft 26.3 基础包已缓存", 1.0f);
        return YES;
    }
    NSString *url = [baseItem[@"url"] isKindOfClass:NSString.class] ? baseItem[@"url"] : @"";
    if (!url.length) {
        if (error) *error = XYCLNetError(@"Minecraft 26.3 基础包下载地址为空", 1);
        return NO;
    }
    NSString *tarPath = [cacheDir stringByAppendingPathComponent:@"horizon-base-26.3.tar"];
    if (!XYCLNetVerifyFile(tarPath, expectedSHA, expectedSize)) {
        if (progress) progress(@"正在连接 Minecraft 26.3 基础包下载线路…", 0.01f);
        NSError *downloadError = nil;
        BOOL ok = XYCLNetDownload(url, tarPath, expectedSHA, expectedSize, ^(unsigned long long received, unsigned long long total, NSString *route) {
            if (!progress) return;
            double fraction = total > 0 ? (double)received / (double)total : 0.0;
            int percent = (int)(MIN(1.0, MAX(0.0, fraction)) * 100.0);
            NSString *line = total > 0
                ? [NSString stringWithFormat:@"下载 Minecraft 26.3 基础包 %d%% · %.1f / %.1f MB · %@", percent, received / 1048576.0, total / 1048576.0, route ?: @"线路"]
                : [NSString stringWithFormat:@"下载 Minecraft 26.3 基础包 · %.1f MB · %@", received / 1048576.0, route ?: @"线路"];
            progress(line, 0.01f + 0.86f * (float)MIN(1.0, MAX(0.0, fraction)));
        }, cancelled, &downloadError);
        if (!ok) {
            if (cancelled && cancelled()) {
                if (error) *error = XYCLNetError(@"已取消", NSURLErrorCancelled);
            } else {
                if (error) *error = XYCLNetError([NSString stringWithFormat:@"下载 Minecraft 26.3 基础包失败：%@", downloadError.localizedDescription ?: @"未知错误"], 2);
            }
            return NO;
        }
    } else {
        if (progress) progress(@"使用已下载的 Minecraft 26.3 基础包", 0.87f);
    }
    if (cancelled && cancelled()) {
        if (error) *error = XYCLNetError(@"已取消", NSURLErrorCancelled);
        return NO;
    }
    if (progress) progress(@"解压 Minecraft 26.3 基础包…", 0.88f);
    NSError *extractError = nil;
    if (!XYCLNetExtractTar(tarPath, cacheDir, ^(float value) {
        if (progress) progress(@"解压 Minecraft 26.3 基础包…", 0.88f + 0.11f * MAX(0.0f, MIN(1.0f, value)));
    }, &extractError)) {
        if (error) *error = XYCLNetError([NSString stringWithFormat:@"解压 Minecraft 26.3 基础包失败：%@", extractError.localizedDescription ?: @"未知错误"], 3);
        return NO;
    }
    objectsIsDir = NO;
    objectsExist = [fm fileExistsAtPath:objectsPath isDirectory:&objectsIsDir] && objectsIsDir;
    if (![fm fileExistsAtPath:indexPath] || ![fm fileExistsAtPath:jarPath] || !objectsExist) {
        if (error) *error = XYCLNetError(@"Minecraft 26.3 基础包内容不完整", 4);
        return NO;
    }
    NSDictionary *newMarker = @{
        @"sha256": expectedSHA ?: @"",
        @"size": @(expectedSize),
        @"version": @"26.3",
        @"installedAt": @( (long long)[NSDate.date timeIntervalSince1970] )
    };
    NSData *markerData = [NSJSONSerialization dataWithJSONObject:newMarker options:0 error:nil];
    [markerData writeToFile:markerPath atomically:YES];
    [fm removeItemAtPath:tarPath error:nil];
    if (progress) progress(@"Minecraft 26.3 基础包解压完成", 1.0f);
    return YES;
}
