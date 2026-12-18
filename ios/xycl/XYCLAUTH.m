#import <Foundation/Foundation.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <SafariServices/SafariServices.h>

static NSString *const NCLRSelectedAccountKey = @"NCLRSelectedAccount";
static NSString *const NCLRAccountsKey = @"NCLRSavedOnlineAccounts";
static NSString *const NCLRAuthSessionErrorDomain = @"NCLRAuthSessionErrorDomain";
typedef NS_ENUM(NSInteger, NCLRAuthSessionErrorCode) {
    NCLRAuthSessionErrorAuthorizationRequired = 1,
    NCLRAuthSessionErrorServerOrNetwork = 2,
    NCLRAuthSessionErrorInvalidResponse = 3,
    NCLRAuthSessionErrorAccountChanged = 4,
    NCLRAuthSessionErrorExchangeRejected = 5,
};

static NSString *NCLRAccountID(NSString *type, NSString *identifier) {
    return [NSString stringWithFormat:@"%@:%@", type, identifier];
}
static NSDictionary *NCLRSavedOnlineAccounts(void) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:NCLRAccountsKey] ?: @{};
}
static void NCLRSetOnlineAccount(NSString *identifier, NSDictionary *profile) {
    NSMutableDictionary *accounts = [NCLRSavedOnlineAccounts() mutableCopy];
    if (profile) accounts[identifier] = profile;
    else [accounts removeObjectForKey:identifier];
    [NSUserDefaults.standardUserDefaults setObject:accounts forKey:NCLRAccountsKey];
}
static NSString *NCLRCanonicalUUID(id value) {
    NSString *uuid = [[NCLRString(value) stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    return uuid.length == 32 && [uuid rangeOfCharacterFromSet:invalid].location == NSNotFound ? uuid : nil;
}
static NSDictionary *NCLRTypedOfflineAccount(NSDictionary *profile) {
    if (!profile) return nil;
    NSMutableDictionary *account = [profile mutableCopy];
    account[@"type"] = @"offline";
    account[@"key"] = NCLRAccountID(@"offline", profile[@"file"]);
    return account;
}
static NSString *XYCLFormEncode(NSString *value) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}
static NSString *XYCLFormBody(NSDictionary *values) {
    NSMutableArray *fields = [NSMutableArray array];
    for (NSString *key in [[values allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        id value = values[key];
        if (![value isKindOfClass:NSString.class]) continue;
        [fields addObject:[NSString stringWithFormat:@"%@=%@", XYCLFormEncode(key), XYCLFormEncode(value)]];
    }
    return [fields componentsJoinedByString:@"&"];
}
static NSData *XYCLSkinMultipartBody(NSString *boundary, NSString *variant, NSData *png) {
    NSMutableData *body = [NSMutableData data];
    [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"variant\"\r\n\r\n%@\r\n", boundary, variant] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"skin.png\"\r\nContent-Type: image/png\r\n\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:png];
    [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    return body;
}

@interface XYCLAuthResult : NSObject
@property (nonatomic, copy) NSString *accessToken;
@property (nonatomic, copy) NSString *refreshToken;
@property (nonatomic, copy) NSString *microsoftAccessToken;
@property (nonatomic, copy) NSString *playerName;
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSDictionary *profile;
@end
@implementation XYCLAuthResult
@end

@interface XYCLAuthExchange : NSObject
@property (nonatomic, strong) NSURLSession *session;
- (instancetype)initWithURLSession:(NSURLSession *)session;
- (void)exchangeMicrosoftAccessToken:(NSString *)accessToken completion:(void (^)(XYCLAuthResult *result, NSError *error))completion;
- (void)renewWithRefreshToken:(NSString *)refreshToken clientId:(NSString *)clientId completion:(void (^)(XYCLAuthResult *result, NSError *error))completion;
@end

@implementation XYCLAuthExchange
- (instancetype)initWithURLSession:(NSURLSession *)session {
    self = [super init];
    if (self) _session = session;
    return self;
}
- (NSError *)errorWithCode:(NCLRAuthSessionErrorCode)code message:(NSString *)message {
    return [NSError errorWithDomain:NCLRAuthSessionErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}
- (NSString *)providerMessage:(NSDictionary *)json fallback:(NSString *)fallback {
    id description = json[@"error_description"];
    if ([description isKindOfClass:NSString.class] && [description length]) return description;
    id message = json[@"Message"];
    if ([message isKindOfClass:NSString.class] && [message length]) return message;
    return fallback;
}
- (void)postForm:(NSString *)urlString body:(NSString *)body completion:(void (^)(NSDictionary *json, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 30.0;
    request.HTTPShouldHandleCookies = NO;
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *networkError) {
        if (networkError) {
            completion(nil, [self errorWithCode:NCLRAuthSessionErrorServerOrNetwork message:networkError.localizedDescription ?: @"认证服务暂时无法连接，请检查网络后重试。"]);
            return;
        }
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            NSString *message = status >= 200 && status < 300 ? @"认证服务返回了不完整的响应，请稍后重试。"
                : [NSString stringWithFormat:@"认证服务返回 HTTP %ld，请稍后重试。", (long)status];
            completion(nil, [self errorWithCode:status >= 200 && status < 300 ? NCLRAuthSessionErrorInvalidResponse : NCLRAuthSessionErrorServerOrNetwork message:message]);
            return;
        }
        completion(json, nil);
    }] resume];
}
- (void)postJSON:(NSString *)urlString body:(NSDictionary *)body completion:(void (^)(NSDictionary *json, NSInteger status, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 30.0;
    request.HTTPShouldHandleCookies = NO;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *networkError) {
        if (networkError) {
            completion(nil, 0, [self errorWithCode:NCLRAuthSessionErrorServerOrNetwork message:networkError.localizedDescription ?: @"认证服务暂时无法连接，请检查网络后重试。"]);
            return;
        }
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            NSString *message = status >= 200 && status < 300 ? @"认证服务返回了不完整的响应，请稍后重试。"
                : [NSString stringWithFormat:@"认证服务返回 HTTP %ld，请稍后重试。", (long)status];
            completion(nil, status, [self errorWithCode:status >= 200 && status < 300 ? NCLRAuthSessionErrorInvalidResponse : NCLRAuthSessionErrorServerOrNetwork message:message]);
            return;
        }
        completion(json, status, nil);
    }] resume];
}
- (void)exchangeMicrosoftAccessToken:(NSString *)accessToken completion:(void (^)(XYCLAuthResult *result, NSError *error))completion {
    NSDictionary *xblBody = @{
        @"Properties": @{ @"AuthMethod": @"RPS", @"SiteName": @"user.auth.xboxlive.com", @"RpsTicket": [NSString stringWithFormat:@"d=%@", accessToken ?: @""] },
        @"RelyingParty": @"http://auth.xboxlive.com",
        @"TokenType": @"JWT",
    };
    __weak typeof(self) weakSelf = self;
    [self postJSON:@"https://user.auth.xboxlive.com/user/authenticate" body:xblBody completion:^(NSDictionary *xbl, NSInteger xblStatus, NSError *xblError) {
        XYCLAuthExchange *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (xblError) { completion(nil, xblError); return; }
        if (xblStatus == 401) {
            completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorExchangeRejected message:[strongSelf providerMessage:xbl fallback:@"Microsoft 授权已失效，请重新登录。"]]);
            return;
        }
        id xblToken = xbl[@"Token"];
        id display = xbl[@"DisplayClaims"];
        id xui = [display isKindOfClass:NSDictionary.class] ? display[@"xui"] : nil;
        id claims = [xui isKindOfClass:NSArray.class] && [xui count] ? [xui firstObject] : nil;
        id uhs = [claims isKindOfClass:NSDictionary.class] ? claims[@"uhs"] : nil;
        if (xblStatus != 200 || ![xblToken isKindOfClass:NSString.class] || ![uhs isKindOfClass:NSString.class] || ![xblToken length] || ![uhs length]) {
            completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:[strongSelf providerMessage:xbl fallback:@"认证服务返回了不完整的响应，请稍后重试。"]]);
            return;
        }
        NSDictionary *xstsBody = @{
            @"Properties": @{ @"SandboxId": @"RETAIL", @"UserTokens": @[xblToken] },
            @"RelyingParty": @"rp://api.minecraftservices.com/",
            @"TokenType": @"JWT",
        };
        [strongSelf postJSON:@"https://xsts.auth.xboxlive.com/xsts/authorize" body:xstsBody completion:^(NSDictionary *xsts, NSInteger xstsStatus, NSError *xstsError) {
            if (xstsError) { completion(nil, xstsError); return; }
            if (xstsStatus == 401) {
                completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorExchangeRejected message:[strongSelf providerMessage:xsts fallback:@"Xbox Live 授权已失效，请重新登录。"]]);
                return;
            }
            id xstsToken = xsts[@"Token"];
            if (xstsStatus != 200 || ![xstsToken isKindOfClass:NSString.class] || ![xstsToken length]) {
                completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:[strongSelf providerMessage:xsts fallback:@"认证服务返回了不完整的响应，请稍后重试。"]]);
                return;
            }
            NSDictionary *mcBody = @{ @"identityToken": [NSString stringWithFormat:@"XBL3.0 x=%@;%@", uhs, xstsToken] };
            [strongSelf postJSON:@"https://api.minecraftservices.com/authentication/login_with_xbox" body:mcBody completion:^(NSDictionary *mc, NSInteger mcStatus, NSError *mcError) {
                if (mcError) { completion(nil, mcError); return; }
                if (mcStatus == 401) {
                    completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorExchangeRejected message:[strongSelf providerMessage:mc fallback:@"Minecraft 授权已失效，请重新登录。"]]);
                    return;
                }
                id mcToken = mc[@"access_token"];
                if (mcStatus != 200 || ![mcToken isKindOfClass:NSString.class] || ![mcToken length]) {
                    completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:[strongSelf providerMessage:mc fallback:@"认证服务返回了不完整的响应，请稍后重试。"]]);
                    return;
                }
                NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile"]];
                request.timeoutInterval = 30.0;
                request.HTTPShouldHandleCookies = NO;
                [request setValue:[NSString stringWithFormat:@"Bearer %@", mcToken] forHTTPHeaderField:@"Authorization"];
                [[strongSelf.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *profileError) {
                    if (profileError) {
                        completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorServerOrNetwork message:profileError.localizedDescription ?: @"认证服务暂时无法连接，请检查网络后重试。"]);
                        return;
                    }
                    NSInteger profileStatus = [(NSHTTPURLResponse *)response statusCode];
                    id profile = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                    if (profileStatus == 401) {
                        completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorExchangeRejected message:@"Minecraft 登录已失效，请重新登录。"]);
                        return;
                    }
                    id name = [profile isKindOfClass:NSDictionary.class] ? profile[@"name"] : nil;
                    id uuid = [profile isKindOfClass:NSDictionary.class] ? profile[@"id"] : nil;
                    if (profileStatus != 200 || ![name isKindOfClass:NSString.class] || ![uuid isKindOfClass:NSString.class] || ![name length] || [uuid length] != 32) {
                        completion(nil, [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:@"认证服务返回了不完整的响应，请稍后重试。"]);
                        return;
                    }
                    XYCLAuthResult *result = [XYCLAuthResult new];
                    result.accessToken = mcToken;
                    result.playerName = name;
                    result.uuid = uuid;
                    result.profile = profile;
                    completion(result, nil);
                }] resume];
            }];
        }];
    }];
}
- (void)renewWithRefreshToken:(NSString *)refreshToken clientId:(NSString *)clientId completion:(void (^)(XYCLAuthResult *result, NSError *error))completion {
    if (refreshToken.length == 0 || clientId.length == 0) {
        completion(nil, [self errorWithCode:NCLRAuthSessionErrorAuthorizationRequired message:@"保存的 Microsoft 续期凭据不完整，请重新登录。"]);
        return;
    }
    NSString *body = XYCLFormBody(@{ @"grant_type": @"refresh_token", @"client_id": clientId, @"refresh_token": refreshToken, @"scope": @"offline_access XboxLive.signin" });
    __weak typeof(self) weakSelf = self;
    [self postForm:@"https://login.microsoftonline.com/consumers/oauth2/v2.0/token" body:body completion:^(NSDictionary *json, NSError *tokenError) {
        if (tokenError) { completion(nil, tokenError); return; }
        XYCLAuthExchange *strongSelf = weakSelf;
        if (!strongSelf) return;
        id accessToken = json[@"access_token"];
        if (![accessToken isKindOfClass:NSString.class] || ![accessToken length]) {
            NSString *code = [json[@"error"] isKindOfClass:NSString.class] ? json[@"error"] : @"";
            BOOL rejected = [code isEqualToString:@"invalid_grant"] || [code isEqualToString:@"unauthorized_client"] || [code isEqualToString:@"interaction_required"];
            NSError *error;
            if (rejected) {
                error = [strongSelf errorWithCode:NCLRAuthSessionErrorAuthorizationRequired message:[strongSelf providerMessage:json fallback:@"Microsoft 授权已失效，请重新登录。"]];
            } else if ([code isEqualToString:@"invalid_request"]) {
                error = [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:@"认证服务返回了不完整的响应，请稍后重试。"];
            } else if (code.length) {
                error = [strongSelf errorWithCode:NCLRAuthSessionErrorServerOrNetwork message:[strongSelf providerMessage:json fallback:@"Microsoft 续期失败，请检查网络后重试。"]];
            } else {
                error = [strongSelf errorWithCode:NCLRAuthSessionErrorInvalidResponse message:@"认证服务返回了不完整的响应，请稍后重试。"];
            }
            completion(nil, error);
            return;
        }
        id rotated = json[@"refresh_token"];
        if (![rotated isKindOfClass:NSString.class] || ![rotated length]) rotated = refreshToken;
        XYCLAuthResult *tokens = [XYCLAuthResult new];
        tokens.accessToken = accessToken;
        tokens.refreshToken = rotated;
        tokens.microsoftAccessToken = accessToken;
        completion(tokens, nil);
    }];
}
@end

typedef void (^XYCLAUTHCompletion)(NSString *token, NSString *name, NSString *error);

@interface XYCLAUTH : NSObject <ASWebAuthenticationPresentationContextProviding>
+ (instancetype)shared;
- (void)startWithBrowserClientId:(NSString *)clientId presenter:(UIViewController *)presenter completion:(XYCLAUTHCompletion)completion;
- (void)startWithClientId:(NSString *)clientId presenter:(UIViewController *)presenter completion:(XYCLAUTHCompletion)completion;
- (void)loadMicrosoftAccount:(NSDictionary *)account;
- (BOOL)removeAccount:(NSDictionary *)account;
- (NSArray<NSDictionary *> *)accounts;
- (NSDictionary *)selectedAccount;
- (BOOL)hasMicrosoftSession;
- (BOOL)canUseAlternativeAccounts;
- (void)selectAccount:(NSDictionary *)account;
- (BOOL)storeSession:(XYCLAuthResult *)session refreshToken:(NSString *)refreshToken;
- (void)refreshAccount:(NSDictionary *)account completion:(void (^)(NSDictionary *renewedAccount, NSError *error))completion;
- (void)refreshSelectedAccount:(void (^)(NSError *error))completion;
- (void)refreshAppearance:(void (^)(NSDictionary *profile))completion;
- (void)uploadSkinData:(NSData *)png variant:(NSString *)variant token:(NSString *)token completion:(void (^)(NSString *error))completion;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BOOL developerPremium;
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, strong) ASWebAuthenticationSession *session;
@property (nonatomic, weak) UIViewController *presenter;
@property (nonatomic, strong) SFSafariViewController *authSafari;
@property (nonatomic, copy) void (^progressHandler)(CGFloat fraction, NSString *status);
@property (nonatomic, strong) NSURLSession *authSession;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray *> *accountRefreshes;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *accountGenerations;
@end

@implementation XYCLAUTH
+ (instancetype)shared {
    static XYCLAUTH *auth;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ auth = [[XYCLAUTH alloc] init]; });
    return auth;
}
- (void)reportProgress:(CGFloat)fraction status:(NSString *)status {
    void (^handler)(CGFloat, NSString *) = self.progressHandler;
    if (!handler) return;
    dispatch_async(dispatch_get_main_queue(), ^{ handler(fraction, status); });
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _token = NCLRReadAccountSecret(kNCLRAccount);
        _name = [NSUserDefaults.standardUserDefaults stringForKey:kNCLRAccountNameKey];
        _uuid = NCLRCanonicalUUID([NSUserDefaults.standardUserDefaults stringForKey:kNCLRAccountUUIDKey]);
        if (_token.length && _uuid && NCLRIsValidPlayerName(_name)) {
            NSString *key = NCLRAccountID(@"msa", _uuid);
            if (!NCLRReadAccountSecret(key)) NCLRWriteAccountSecret(key, _token);
            if (!NCLRSavedOnlineAccounts()[key]) {
                NCLRSetOnlineAccount(key, @{@"key": key, @"type": @"msa", @"uuid": _uuid, @"name": _name});
            }
        }
        [NSFileManager.defaultManager createDirectoryAtPath:NCLROfflineDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
        _developerPremium = NO;
        _authSession = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
        _accountRefreshes = [NSMutableDictionary dictionary];
        _accountGenerations = [NSMutableDictionary dictionary];
    }
    return self;
}
- (NSArray<NSDictionary *> *)accounts {
    NSArray *online = [NCLRSavedOnlineAccounts().allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult kind = [a[@"type"] compare:b[@"type"]];
        return kind == NSOrderedSame ? [a[@"name"] localizedStandardCompare:b[@"name"]] : kind;
    }];
    NSMutableArray *accounts = [online mutableCopy];
    for (NSDictionary *profile in NCLROfflineProfiles()) [accounts addObject:NCLRTypedOfflineAccount(profile)];
    return accounts;
}
- (NSDictionary *)selectedAccount {
    NSString *selected = [NSUserDefaults.standardUserDefaults stringForKey:NCLRSelectedAccountKey];
    for (NSDictionary *profile in self.accounts) {
        if ([profile[@"key"] isEqual:selected]) return profile;
    }
    NSDictionary *microsoft = self.uuid ? NCLRSavedOnlineAccounts()[NCLRAccountID(@"msa", self.uuid)] : nil;
    return microsoft ?: NCLRTypedOfflineAccount(NCLRActiveOfflineProfile()) ?: self.accounts.firstObject;
}
- (BOOL)hasMicrosoftSession {
    for (NSDictionary *profile in NCLRSavedOnlineAccounts().allValues) {
        if (![profile[@"type"] isEqual:@"msa"]) continue;
        NSString *token = NCLRReadAccountSecret(profile[@"key"]);
        if (token.length && !NCLRTokenExpired(token)) return YES;
        if (NCLRAuthCanRenewAccount(profile[@"key"])) return YES;
    }
    return NO;
}
- (BOOL)canUseAlternativeAccounts {
    return !NCLRRequiresMicrosoftAccount() || self.hasMicrosoftSession;
}
- (void)loadMicrosoftAccount:(NSDictionary *)account {
    self.token = account ? NCLRReadAccountSecret(account[@"key"]) : nil;
    self.uuid = account[@"uuid"];
    self.name = account[@"name"];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (self.uuid) [defaults setObject:self.uuid forKey:kNCLRAccountUUIDKey]; else [defaults removeObjectForKey:kNCLRAccountUUIDKey];
    if (self.name) [defaults setObject:self.name forKey:kNCLRAccountNameKey]; else [defaults removeObjectForKey:kNCLRAccountNameKey];
    NCLRWriteAccountSecret(kNCLRAccount, self.token);
}
- (BOOL)storeSession:(XYCLAuthResult *)session refreshToken:(NSString *)refreshToken {
    if (!session || session.uuid.length == 0 || session.playerName.length == 0 || session.accessToken.length == 0) return NO;
    NSString *uuid = session.uuid.lowercaseString;
    NSString *key = NCLRAccountID(@"msa", uuid);
    NSMutableDictionary *profile = [NCLRSavedOnlineAccounts()[key] mutableCopy] ?: [NSMutableDictionary dictionary];
    profile[@"key"] = key;
    profile[@"type"] = @"msa";
    profile[@"uuid"] = uuid;
    profile[@"name"] = session.playerName;
    if (!NCLRWriteAccountSecret(key, session.accessToken)) return NO;
    if (refreshToken.length && !NCLRWriteAccountSecret(NCLRAuthRefreshKey(key), refreshToken)) return NO;
    if (session.microsoftAccessToken.length && !NCLRWriteAccountSecret(NCLRAuthCachedMicrosoftKey(key), session.microsoftAccessToken)) return NO;
    NCLRSetOnlineAccount(key, profile);
    NCLRSaveAppearance(session.profile);
    if ([self.uuid isEqualToString:uuid]) {
        self.token = session.accessToken;
        self.name = session.playerName;
        NCLRWriteAccountSecret(kNCLRAccount, self.token);
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults setObject:self.uuid forKey:kNCLRAccountUUIDKey];
        [defaults setObject:self.name forKey:kNCLRAccountNameKey];
    }
    return YES;
}
- (NSUInteger)beginAccountRefresh:(NSString *)key {
    @synchronized (self.accountGenerations) {
        NSUInteger generation = self.accountGenerations[key].unsignedIntegerValue + 1;
        self.accountGenerations[key] = @(generation);
        return generation;
    }
}
- (BOOL)isAccountRefreshCurrent:(NSString *)key generation:(NSUInteger)generation {
    @synchronized (self.accountGenerations) {
        return self.accountGenerations[key].unsignedIntegerValue == generation && NCLRSavedOnlineAccounts()[key] != nil;
    }
}
- (BOOL)persistRenewalTokens:(XYCLAuthResult *)result account:(NSDictionary *)account generation:(NSUInteger)generation {
    if (!result) return NO;
    NSString *key = account[@"key"];
    @synchronized (self.accountGenerations) {
        if (![self isAccountRefreshCurrent:key generation:generation]) return NO;
        if (result.refreshToken.length && !NCLRWriteAccountSecret(NCLRAuthRefreshKey(key), result.refreshToken)) return NO;
        if (result.microsoftAccessToken.length && !NCLRWriteAccountSecret(NCLRAuthCachedMicrosoftKey(key), result.microsoftAccessToken)) return NO;
        return YES;
    }
}
- (NSError *)accountChangedError {
    return [NSError errorWithDomain:NCLRAuthSessionErrorDomain code:NCLRAuthSessionErrorAccountChanged userInfo:@{NSLocalizedDescriptionKey: @"账号已更改，请重新选择账号。"}];
}
- (NSError *)renewalErrorWithCode:(NCLRAuthSessionErrorCode)code message:(NSString *)message {
    return [NSError errorWithDomain:NCLRAuthSessionErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}
- (void)completeRenewalFailure:(NSString *)key generation:(NSUInteger)generation error:(NSError *)error {
    NSArray *waiters;
    @synchronized (self.accountRefreshes) {
        if (![self isAccountRefreshCurrent:key generation:generation]) return;
        waiters = [self.accountRefreshes[key] copy];
        [self.accountRefreshes removeObjectForKey:key];
    }
    if (error.code == NCLRAuthSessionErrorAuthorizationRequired) {
        NCLRWriteAccountSecret(NCLRAuthRefreshKey(key), nil);
        NCLRWriteAccountSecret(NCLRAuthCachedMicrosoftKey(key), nil);
    }
    for (void (^waiter)(NSDictionary *, NSError *) in waiters) {
        dispatch_async(dispatch_get_main_queue(), ^{
            waiter(nil, [self isAccountRefreshCurrent:key generation:generation] ? error : [self accountChangedError]);
        });
    }
}
- (void)refreshAccount:(NSDictionary *)account completion:(void (^)(NSDictionary *, NSError *))completion {
    NSUInteger generation = 0;
    NSString *key = account[@"key"];
    if (![account[@"type"] isEqual:@"msa"] || key.length == 0) {
        completion(nil, [self renewalErrorWithCode:NCLRAuthSessionErrorAuthorizationRequired message:@"当前账号没有可续期的 Microsoft 登录凭据。"]);
        return;
    }
    @synchronized (self.accountRefreshes) {
        if (!NCLRSavedOnlineAccounts()[key]) {
            completion(nil, [self accountChangedError]);
            return;
        }
        NSArray *waiters = self.accountRefreshes[key];
        if (waiters.count) {
            self.accountRefreshes[key] = [waiters arrayByAddingObject:[completion copy]];
            return;
        }
        self.accountRefreshes[key] = @[[completion copy]];
        [self beginAccountRefresh:key];
        generation = self.accountGenerations[key].unsignedIntegerValue;
    }
    NSString *refreshToken = NCLRAuthRefreshToken(key);
    if (refreshToken.length == 0) {
        NSString *microsoftToken = NCLRAuthCachedMicrosoftToken(key);
        if (microsoftToken.length == 0 || NCLRTokenExpired(microsoftToken)) {
            [self completeRenewalFailure:key generation:generation error:[self renewalErrorWithCode:NCLRAuthSessionErrorAuthorizationRequired message:@"保存的 Microsoft 续期凭据不完整，请重新登录。"]];
            return;
        }
        [self exchangeCachedMicrosoftToken:microsoftToken account:account generation:generation];
        return;
    }
    NSString *clientId = XYCLStore.shared.clientId;
    if (clientId.length == 0) clientId = kNCLRDefaultClientID;
    XYCLAuthExchange *exchange = [[XYCLAuthExchange alloc] initWithURLSession:self.authSession];
    __weak typeof(self) weakSelf = self;
    [exchange renewWithRefreshToken:refreshToken clientId:clientId completion:^(XYCLAuthResult *result, NSError *error) {
        XYCLAUTH *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) { [strongSelf completeRenewalFailure:key generation:generation error:error]; return; }
        if (result.microsoftAccessToken.length == 0) {
            [strongSelf completeRenewalFailure:key generation:generation error:[strongSelf renewalErrorWithCode:NCLRAuthSessionErrorInvalidResponse message:@"Microsoft 续期响应不完整，请稍后重试。"]];
            return;
        }
        if (![strongSelf persistRenewalTokens:result account:account generation:generation]) {
            [strongSelf completeRenewalFailure:key generation:generation error:[strongSelf isAccountRefreshCurrent:key generation:generation]
                ? [strongSelf renewalErrorWithCode:NCLRAuthSessionErrorServerOrNetwork message:@"无法保存续期凭据，请稍后重试。"]
                : [strongSelf accountChangedError]];
            return;
        }
        [strongSelf exchangeCachedMicrosoftToken:result.microsoftAccessToken account:account generation:generation];
    }];
}
- (void)exchangeCachedMicrosoftToken:(NSString *)microsoftToken account:(NSDictionary *)account generation:(NSUInteger)generation {
    XYCLAuthExchange *exchange = [[XYCLAuthExchange alloc] initWithURLSession:self.authSession];
    __weak typeof(self) weakSelf = self;
    [exchange exchangeMicrosoftAccessToken:microsoftToken completion:^(XYCLAuthResult *result, NSError *error) {
        XYCLAUTH *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *key = account[@"key"];
        NSArray *waiters;
        @synchronized (strongSelf.accountRefreshes) {
            if (![strongSelf isAccountRefreshCurrent:key generation:generation]) return;
            waiters = [strongSelf.accountRefreshes[key] copy];
            [strongSelf.accountRefreshes removeObjectForKey:key];
        }
        if (!error && ![strongSelf isAccountRefreshCurrent:key generation:generation]) error = [strongSelf accountChangedError];
        if (!error) result.refreshToken = NCLRAuthRefreshToken(key);
        [strongSelf finishAccountRefresh:account key:key generation:generation result:result error:error waiters:waiters];
    }];
}
- (void)finishAccountRefresh:(NSDictionary *)account key:(NSString *)key generation:(NSUInteger)generation result:(XYCLAuthResult *)result error:(NSError *)error waiters:(NSArray *)waiters {
    NSDictionary *renewed = nil;
    if (!error) {
        @synchronized (self.accountGenerations) {
            if (![self isAccountRefreshCurrent:key generation:generation]) {
                error = [self accountChangedError];
            } else if (![result.uuid.lowercaseString isEqual:account[@"uuid"]]) {
                error = [self renewalErrorWithCode:NCLRAuthSessionErrorAuthorizationRequired message:@"续期后返回了另一个 Minecraft 账号，请重新登录。"];
            } else if ([self storeSession:result refreshToken:result.refreshToken]) {
                renewed = NCLRSavedOnlineAccounts()[key];
            } else {
                error = [self renewalErrorWithCode:NCLRAuthSessionErrorServerOrNetwork message:@"无法保存续期后的登录凭据，请稍后重试。"];
            }
        }
        if (!error) {
            [[NSNotificationCenter defaultCenter] postNotificationName:NCLRAuthSessionChangedNotification object:self userInfo:@{@"key": key}];
        }
    }
    for (void (^waiter)(NSDictionary *, NSError *) in waiters) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self isAccountRefreshCurrent:key generation:generation]) waiter(nil, [self accountChangedError]);
            else waiter(renewed, error);
        });
    }
    @synchronized (self.accountRefreshes) {
        [self.accountRefreshes removeObjectForKey:key];
    }
}
- (void)refreshSelectedAccount:(void (^)(NSError *))completion {
    NSDictionary *account = self.selectedAccount;
    if (!account || ![account[@"type"] isEqual:@"msa"]) { completion(nil); return; }
    NSString *token = NCLRReadAccountSecret(account[@"key"]);
    if (token.length && !NCLRTokenExpired(token)) { completion(nil); return; }
    [self refreshAccount:account completion:^(NSDictionary *renewed, NSError *error) {
        if (error) { completion(error); return; }
        if ([self.selectedAccount[@"key"] isEqual:account[@"key"]]) [self loadMicrosoftAccount:renewed];
        completion(nil);
    }];
}
- (void)selectAccount:(NSDictionary *)account {
    if ([account[@"type"] isEqual:@"msa"]) [self loadMicrosoftAccount:account];
    [NSUserDefaults.standardUserDefaults setObject:account[@"key"] forKey:NCLRSelectedAccountKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:NCLRAvatarUpdatedNotification object:self];
}
- (BOOL)removeAccount:(NSDictionary *)account {
    NSString *key = account[@"key"];
    if ([account[@"type"] isEqual:@"offline"]) {
        NSString *path = [NCLROfflineDirectory() stringByAppendingPathComponent:account[@"file"]];
        NSError *error = nil;
        if (![NSFileManager.defaultManager removeItemAtPath:path error:&error] &&
            !([error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileNoSuchFileError)) return NO;
    } else {
        NSUInteger previousGeneration = self.accountGenerations[key].unsignedIntegerValue;
        [self beginAccountRefresh:key];
        NSArray *secretKeys = @[key, NCLRAuthRefreshKey(key), NCLRAuthCachedMicrosoftKey(key)];
        NSMutableDictionary<NSString *, NSString *> *savedSecrets = [NSMutableDictionary dictionary];
        for (NSString *secretKey in secretKeys) {
            NSString *value = NCLRReadAccountSecret(secretKey);
            if (value.length) savedSecrets[secretKey] = value;
            if (!NCLRWriteAccountSecret(secretKey, nil)) {
                self.accountGenerations[key] = @(previousGeneration);
                for (NSString *restoreKey in savedSecrets) NCLRWriteAccountSecret(restoreKey, savedSecrets[restoreKey]);
                return NO;
            }
        }
        NCLRSetOnlineAccount(key, nil);
        if ([account[@"type"] isEqual:@"msa"] && [self.uuid isEqual:account[@"uuid"]]) [self loadMicrosoftAccount:nil];
    }
    NSArray *waiters;
    @synchronized (self.accountRefreshes) {
        waiters = [self.accountRefreshes[key] copy];
        [self.accountRefreshes removeObjectForKey:key];
    }
    for (void (^waiter)(NSDictionary *, NSError *) in waiters) {
        dispatch_async(dispatch_get_main_queue(), ^{ waiter(nil, [self accountChangedError]); });
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([[defaults stringForKey:NCLRSelectedAccountKey] isEqual:key]) [defaults removeObjectForKey:NCLRSelectedAccountKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:NCLRAvatarUpdatedNotification object:self];
    return YES;
}
- (void)postForm:(NSString *)urlString body:(NSDictionary *)values completion:(void (^)(NSDictionary *json, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 30.0;
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [XYCLFormBody(values) dataUsingEncoding:NSUTF8StringEncoding];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) { completion(nil, error); return; }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            completion(nil, [NSError errorWithDomain:NCLRAuthSessionErrorDomain code:NCLRAuthSessionErrorInvalidResponse userInfo:@{NSLocalizedDescriptionKey: @"登录服务器返回了无法解析的响应"}]);
            return;
        }
        completion(json, nil);
    }] resume];
}
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return self.presenter.view.window ?: UIWindow.new;
}
- (void)startWithBrowserClientId:(NSString *)clientId presenter:(UIViewController *)presenter completion:(XYCLAUTHCompletion)completion {
    if (clientId.length == 0) { completion(nil, nil, @"未配置 Azure Client ID"); return; }
    self.presenter = presenter;
    [self reportProgress:0.08 status:@"正在打开 Microsoft 登录页…"];
    unsigned char random[48];
    arc4random_buf(random, sizeof(random));
    NSData *randomData = [NSData dataWithBytes:random length:sizeof(random)];
    NSString *verifier = [[randomData base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    verifier = [verifier stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    verifier = [verifier stringByReplacingOccurrencesOfString:@"=" withString:@""];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(verifier.UTF8String, (CC_LONG)strlen(verifier.UTF8String), digest);
    NSData *digestData = [NSData dataWithBytes:digest length:sizeof(digest)];
    NSString *challenge = [[digestData base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    challenge = [challenge stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    challenge = [challenge stringByReplacingOccurrencesOfString:@"=" withString:@""];
    NSURLComponents *components = [NSURLComponents componentsWithString:@"https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize"];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"client_id" value:clientId],
        [NSURLQueryItem queryItemWithName:@"response_type" value:@"code"],
        [NSURLQueryItem queryItemWithName:@"redirect_uri" value:@"nclr://auth"],
        [NSURLQueryItem queryItemWithName:@"scope" value:@"offline_access XboxLive.signin"],
        [NSURLQueryItem queryItemWithName:@"code_challenge" value:challenge],
        [NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"S256"],
        [NSURLQueryItem queryItemWithName:@"prompt" value:@"select_account"],
    ];
    __weak typeof(self) weakSelf = self;
    ASWebAuthenticationSession *session = [[ASWebAuthenticationSession alloc] initWithURL:components.URL callbackURLScheme:@"nclr" completionHandler:^(NSURL *callbackURL, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ weakSelf.session = nil; });
        if (error != nil || callbackURL == nil) {
            BOOL cancelled = callbackURL == nil && (!error ||
                ([error.domain isEqual:ASWebAuthenticationSessionErrorDomain] && error.code == ASWebAuthenticationSessionErrorCodeCanceledLogin));
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, cancelled ? nil : error.localizedDescription); });
            return;
        }
        NSURLComponents *result = [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO];
        NSMutableDictionary *query = [NSMutableDictionary dictionary];
        for (NSURLQueryItem *item in result.queryItems) {
            if (item.name.length > 0 && item.value.length > 0) query[item.name] = item.value;
        }
        NSString *code = query[@"code"];
        NSString *oauthError = query[@"error_description"] ?: query[@"error"];
        if (code.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, oauthError ?: @"登录页没有返回授权码"); });
            return;
        }
        NSDictionary *form = @{
            @"grant_type": @"authorization_code",
            @"client_id": clientId,
            @"code": code,
            @"redirect_uri": @"nclr://auth",
            @"code_verifier": verifier,
            @"scope": @"offline_access XboxLive.signin",
        };
        [weakSelf reportProgress:0.35 status:@"已获取授权，正在换取令牌…"];
        [weakSelf postForm:@"https://login.microsoftonline.com/consumers/oauth2/v2.0/token" body:form completion:^(NSDictionary *json, NSError *tokenError) {
            id access = json[@"access_token"];
            if (tokenError || ![access isKindOfClass:NSString.class] || ![access length]) {
                NSString *message = tokenError.localizedDescription ?: NCLRString(json[@"error_description"]) ?: @"授权码换取令牌失败";
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, message); });
                return;
            }
            NSString *refreshToken = NCLRString(json[@"refresh_token"]);
            if (refreshToken.length == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, @"Microsoft 未返回续期凭据，请重新登录。"); });
                return;
            }
            XYCLAUTH *strongSelf = weakSelf;
            if (!strongSelf) return;
            XYCLAuthExchange *exchange = [[XYCLAuthExchange alloc] initWithURLSession:strongSelf.authSession];
            [exchange exchangeMicrosoftAccessToken:access completion:^(XYCLAuthResult *result, NSError *exchangeError) {
                [strongSelf completeMicrosoftSession:result refreshToken:refreshToken completion:completion];
            }];
        }];
    }];
    session.presentationContextProvider = self;
    session.prefersEphemeralWebBrowserSession = NO;
    self.session = session;
    if (![session start]) completion(nil, nil, @"无法启动系统登录浏览器");
}
- (void)startWithClientId:(NSString *)clientId presenter:(UIViewController *)presenter completion:(XYCLAUTHCompletion)completion {
    if (clientId.length == 0) { completion(nil, nil, @"请先配置 Azure Client ID"); return; }
    __weak typeof(self) weakSelf = self;
    NSString *body = [NSString stringWithFormat:@"client_id=%@&scope=%@", XYCLFormEncode(clientId), XYCLFormEncode(@"offline_access XboxLive.signin")];
    [self postRawForm:@"https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode" body:body completion:^(NSDictionary *json, NSError *error) {
        if (error || json[@"error"]) {
            NSString *message = error.localizedDescription ?: NCLRString(json[@"error_description"]) ?: @"无法开始登录";
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, message); });
            return;
        }
        NSString *deviceCode = NCLRString(json[@"device_code"]);
        NSString *userCode = NCLRString(json[@"user_code"]);
        NSString *verification = NCLRString(json[@"verification_uri"]) ?: NCLRString(json[@"verification_url"]);
        NSInteger interval = [json[@"interval"] integerValue];
        if (deviceCode.length == 0 || userCode.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, @"设备码响应不完整"); });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"使用 Microsoft 登录" message:[NSString stringWithFormat:@"在浏览器打开登录页，输入代码：\n\n%@", userCode] preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"复制代码" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                UIPasteboard.generalPasteboard.string = userCode;
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"打开系统登录页" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                UIPasteboard.generalPasteboard.string = userCode;
                NSURL *url = verification.length > 0 ? [NSURL URLWithString:verification] : nil;
                [alert dismissViewControllerAnimated:YES completion:^{
                    if (url != nil) {
                        SFSafariViewController *safari = [[SFSafariViewController alloc] initWithURL:url];
                        weakSelf.authSafari = safari;
                        [presenter presentViewController:safari animated:YES completion:nil];
                    }
                    [weakSelf pollWithClientId:clientId deviceCode:deviceCode interval:MAX(interval, 5) presenter:presenter completion:completion];
                }];
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [presenter presentViewController:alert animated:YES completion:nil];
        });
    }];
}
- (void)postRawForm:(NSString *)urlString body:(NSString *)body completion:(void (^)(NSDictionary *json, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 30.0;
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) { completion(nil, error); return; }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            completion(nil, [NSError errorWithDomain:NCLRAuthSessionErrorDomain code:NCLRAuthSessionErrorInvalidResponse userInfo:@{NSLocalizedDescriptionKey: @"登录服务器返回了无法解析的响应"}]);
            return;
        }
        completion(json, nil);
    }] resume];
}
- (void)pollWithClientId:(NSString *)clientId deviceCode:(NSString *)deviceCode interval:(NSInteger)interval presenter:(UIViewController *)presenter completion:(XYCLAUTHCompletion)completion {
    __weak typeof(self) weakSelf = self;
    NSString *body = [NSString stringWithFormat:@"grant_type=urn:ietf:params:oauth:grant-type:device_code&client_id=%@&device_code=%@", XYCLFormEncode(clientId), XYCLFormEncode(deviceCode)];
    [self postRawForm:@"https://login.microsoftonline.com/consumers/oauth2/v2.0/token" body:body completion:^(NSDictionary *json, NSError *error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, error.localizedDescription); });
            return;
        }
        NSString *accessToken = NCLRString(json[@"access_token"]);
        if (accessToken.length > 0) {
            NSString *refreshToken = NCLRString(json[@"refresh_token"]);
            if (refreshToken.length == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, @"Microsoft 未返回续期凭据，请重新登录。"); });
                return;
            }
            XYCLAUTH *strongSelf = weakSelf;
            if (!strongSelf) return;
            XYCLAuthExchange *exchange = [[XYCLAuthExchange alloc] initWithURLSession:strongSelf.authSession];
            [exchange exchangeMicrosoftAccessToken:accessToken completion:^(XYCLAuthResult *result, NSError *exchangeError) {
                [strongSelf completeMicrosoftSession:result refreshToken:refreshToken completion:completion];
            }];
            return;
        }
        NSString *code = NCLRString(json[@"error"]);
        if ([code isEqualToString:@"authorization_pending"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [weakSelf pollWithClientId:clientId deviceCode:deviceCode interval:interval presenter:presenter completion:completion];
            });
            return;
        }
        if ([code isEqualToString:@"slow_down"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval + 5) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [weakSelf pollWithClientId:clientId deviceCode:deviceCode interval:interval + 5 presenter:presenter completion:completion];
            });
            return;
        }
        NSString *message = NCLRString(json[@"error_description"]) ?: code ?: @"登录未完成";
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil, message); });
    }];
}
- (void)refreshAppearance:(void (^)(NSDictionary *))completion {
    NSString *uuid = self.uuid;
    NSString *token = self.token;
    if (!uuid.length || !token.length) return;
    if (NCLRTokenExpired(token)) {
        [self refreshSelectedAccount:^(NSError *error) {
            if (!error) [self refreshAppearance:completion];
        }];
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile"]];
    request.timeoutInterval = 10.0;
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id profile = !error && [(NSHTTPURLResponse *)response statusCode] == 200 && data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self.uuid isEqualToString:uuid] || ![self.token isEqualToString:token]) return;
            if (![profile isKindOfClass:NSDictionary.class] || ![profile[@"id"] isEqualToString:uuid]) return;
            NCLRSaveAppearance(profile);
            completion(profile);
        });
    }] resume];
}
- (void)uploadSkinData:(NSData *)png variant:(NSString *)variant token:(NSString *)token completion:(void (^)(NSString *error))completion {
    if (png.length == 0) { completion(@"皮肤文件为空"); return; }
    if (token.length == 0 || NCLRTokenExpired(token)) { completion(@"请先登录 Microsoft 正版账号"); return; }
    NSString *boundary = [NSString stringWithFormat:@"XYCL-%@", NSUUID.UUID.UUIDString];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile/skins"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 25.0;
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = XYCLSkinMultipartBody(boundary, variant ?: @"classic", png);
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        NSDictionary *json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) { completion(error.localizedDescription ?: @"无法连接 Minecraft 皮肤服务"); return; }
            if (status == 200 || status == 204) { completion(nil); return; }
            NSString *message = [json isKindOfClass:NSDictionary.class] ? (NCLRString(json[@"errorMessage"]) ?: NCLRString(json[@"path"])) : nil;
            completion(message.length ? message : [NSString stringWithFormat:@"同步失败（HTTP %ld）", (long)status]);
        });
    }] resume];
}
- (void)completeMicrosoftSession:(XYCLAuthResult *)result refreshToken:(NSString *)refreshToken completion:(XYCLAUTHCompletion)completion {
    if (!result) { completion(nil, nil, @"无法完成 Microsoft 登录，请重试。"); return; }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self storeSession:result refreshToken:refreshToken]) {
            completion(nil, nil, @"无法保存 Microsoft 登录凭据。");
            return;
        }
        NSDictionary *account = NCLRSavedOnlineAccounts()[NCLRAccountID(@"msa", result.uuid.lowercaseString)];
        [self loadMicrosoftAccount:account];
        [self.authSafari dismissViewControllerAnimated:YES completion:nil];
        self.authSafari = nil;
        [self reportProgress:1.0 status:@"登录完成"];
        completion(result.accessToken, result.playerName, nil);
    });
}
@end
