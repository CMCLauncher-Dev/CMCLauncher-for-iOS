#import "CMCMicrosoftOAuth.h"
#import "../config.h"

#ifndef CMC_MS_CLIENT_ID
#define CMC_MS_CLIENT_ID ""
#endif

static NSString * const CMCIdentityEndpoint = @"https://login.microsoftonline.com/consumers/oauth2/v2.0/";
static NSString * const CMCIdentityScope = @"XboxLive.signin offline_access";

static NSString *CMCText(id value) {
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}

static NSError *CMCOAuthError(NSString *message) {
    return [NSError errorWithDomain:@"com.cmc.launcher.microsoft" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

@interface CMCMicrosoftOAuth ()
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, copy) CMCOAuthResult result;
@property(nonatomic, copy) NSString *deviceCode;
@property(nonatomic, strong) NSDate *expires;
@property(nonatomic) NSTimeInterval interval;
@end

@implementation CMCMicrosoftOAuth

+ (NSString *)clientID { return @CMC_MS_CLIENT_ID; }

- (void)finish:(NSString *)access refresh:(NSString *)refresh error:(NSError *)error {
    CMCOAuthResult callback = self.result;
    self.result = nil;
    self.deviceCode = nil;
    [self.session invalidateAndCancel];
    self.session = nil;
    if (callback) callback(access, refresh, error);
}

- (void)cancel {
    [self finish:nil refresh:nil error:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
}

- (BOOL)begin:(CMCOAuthResult)completion {
    NSAssert(NSThread.isMainThread, @"OAuth session must start on the main thread");
    if (self.result) [self cancel];
    if (![self.class.clientID isKindOfClass:NSString.class] || self.class.clientID.length != 36 || ![[NSUUID alloc] initWithUUIDString:self.class.clientID]) {
        if (completion) completion(nil, nil, CMCOAuthError(@"This build needs the cmclauncher Microsoft application ID."));
        return NO;
    }
    self.result = completion;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 25;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    self.session = [NSURLSession sessionWithConfiguration:config];
    return YES;
}

- (void)post:(NSString *)path fields:(NSDictionary<NSString *,NSString *> *)fields reply:(void (^)(NSInteger, NSDictionary *, NSError *))reply {
    NSCharacterSet *plain = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSMutableArray *pairs = [NSMutableArray arrayWithCapacity:fields.count];
    for (NSString *key in fields) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", [key stringByAddingPercentEncodingWithAllowedCharacters:plain], [fields[key] stringByAddingPercentEncodingWithAllowedCharacters:plain]]];
    }
    NSURL *url = [NSURL URLWithString:[CMCIdentityEndpoint stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    NSURLSession *session = self.session;
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.session == session && self.result) reply([(NSHTTPURLResponse *)response statusCode], [json isKindOfClass:NSDictionary.class] ? json : @{}, error);
        });
    }] resume];
}

- (void)startWithCode:(CMCDeviceCodeHandler)showCode completion:(CMCOAuthResult)completion {
    if (![self begin:completion]) return;
    [self post:@"devicecode" fields:@{@"client_id":self.class.clientID, @"scope":CMCIdentityScope} reply:^(NSInteger status, NSDictionary *json, NSError *error) {
        NSString *code = CMCText(json[@"user_code"]);
        self.deviceCode = CMCText(json[@"device_code"]);
        NSInteger lifetime = [json[@"expires_in"] respondsToSelector:@selector(integerValue)] ? [json[@"expires_in"] integerValue] : 0;
        if (error || status != 200 || !code || !self.deviceCode || lifetime <= 0) {
            [self finish:nil refresh:nil error:error ?: CMCOAuthError(@"Microsoft could not start device sign-in. Check connectivity and the application's public-client registration.")];
            return;
        }
        self.expires = [NSDate dateWithTimeIntervalSinceNow:lifetime];
        self.interval = [json[@"interval"] respondsToSelector:@selector(integerValue)] ? MAX(5, [json[@"interval"] integerValue]) : 5;
        NSString *verification = [json[@"verification_uri"] isKindOfClass:NSString.class] ? json[@"verification_uri"] : @"https://microsoft.com/devicelogin";
        NSURL *verificationURL = [NSURL URLWithString:verification];
        if (![verificationURL.scheme.lowercaseString isEqualToString:@"https"] || !verificationURL.host.length) {
            [self finish:nil refresh:nil error:CMCOAuthError(@"Microsoft returned an invalid device sign-in address.")];
            return;
        }
        showCode(code, verificationURL);
        [self schedulePoll];
    }];
}

- (void)schedulePoll {
    if (!self.result) return;
    NSTimeInterval remaining = self.expires.timeIntervalSinceNow;
    if (remaining <= 0) {
        [self finish:nil refresh:nil error:CMCOAuthError(@"This code expired. Start Microsoft sign-in again.")];
        return;
    }
    NSURLSession *session = self.session;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(remaining, self.interval) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self.result || self.session != session) return;
        if (self.expires.timeIntervalSinceNow <= 0) { [self schedulePoll]; return; }
        [self post:@"token" fields:@{@"client_id":self.class.clientID, @"device_code":self.deviceCode, @"grant_type":@"urn:ietf:params:oauth:grant-type:device_code"} reply:^(NSInteger status, NSDictionary *json, NSError *error) {
            NSString *reason = CMCText(json[@"error"]);
            if ([reason isEqualToString:@"slow_down"] || status == 429 || status >= 500 || error) {
                self.interval += 5;
                [self schedulePoll];
            } else if ([reason isEqualToString:@"authorization_pending"]) {
                [self schedulePoll];
            } else {
                [self accept:json status:status previous:nil];
            }
        }];
    });
}

- (void)accept:(NSDictionary *)json status:(NSInteger)status previous:(NSString *)previous {
    NSString *access = CMCText(json[@"access_token"]);
    NSString *refresh = CMCText(json[@"refresh_token"]) ?: previous;
    if (status == 200 && access && refresh && [CMCText(json[@"token_type"]).lowercaseString isEqualToString:@"bearer"]) {
        [self finish:access refresh:refresh error:nil];
        return;
    }
    NSString *reason = CMCText(json[@"error"]);
    NSString *message = @"Microsoft sign-in failed. Sign in again from Accounts.";
    if ([reason isEqualToString:@"expired_token"]) message = @"This code expired. Start Microsoft sign-in again.";
    if ([reason isEqualToString:@"authorization_declined"] || [reason isEqualToString:@"access_denied"]) message = @"Microsoft sign-in was declined.";
    [self finish:nil refresh:nil error:CMCOAuthError(message)];
}

- (void)refresh:(NSString *)refreshToken completion:(CMCOAuthResult)completion {
    if (![self begin:completion]) return;
    if (!refreshToken.length) {
        [self finish:nil refresh:nil error:CMCOAuthError(@"Sign in again from Accounts to renew this session.")];
        return;
    }
    [self post:@"token" fields:@{@"client_id":self.class.clientID, @"refresh_token":refreshToken, @"grant_type":@"refresh_token", @"scope":CMCIdentityScope} reply:^(NSInteger status, NSDictionary *json, NSError *error) {
        if (error) [self finish:nil refresh:nil error:error];
        else [self accept:json status:status previous:refreshToken];
    }];
}

@end
