#import "AFNetworking.h"
#import "BaseAuthenticator.h"
#import "CMCMicrosoftOAuth.h"
#import "../LauncherPreferences.h"
#import "../ios_uikit_bridge.h"
#import "../utils.h"
#include <Security/Security.h>

@interface MicrosoftAuthenticator ()
@property(nonatomic, strong) CMCMicrosoftOAuth *oauthSession;
@end

@implementation MicrosoftAuthenticator

- (void)reportProgress:(NSString *)message callback:(Callback)callback {
    dispatch_async(dispatch_get_main_queue(), ^{ callback(message, YES); });
}

- (void)reportError:(NSError *)error callback:(Callback)callback {
    NSError *result = error ?: [NSError errorWithDomain:@"com.cmc.launcher.microsoft" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Microsoft sign-in failed. Try again from Accounts."}];
    dispatch_async(dispatch_get_main_queue(), ^{ callback(result, NO); });
}

- (void)acquireAccessToken:(NSString *)source refresh:(BOOL)refresh callback:(Callback)callback {
    [self reportProgress:localize(@"login.msa.progress.acquireAccessToken", nil) callback:callback];
    CMCMicrosoftOAuth *oauth = [CMCMicrosoftOAuth new];
    self.oauthSession = oauth;
    CMCOAuthResult completion = ^(NSString *access, NSString *refreshToken, NSError *error) {
        self.oauthSession = nil;
        if (error || !access.length || !refreshToken.length) {
            [self reportError:error callback:callback];
            return;
        }
        self.authData[@"msaRefreshToken"] = refreshToken;
        [self acquireXBLToken:access callback:callback];
    };
    if (refresh) {
        [oauth refresh:source completion:completion];
    } else {
        [oauth startWithCode:^(NSString *code, NSURL *url) {
            callback(@{@"userCode":code, @"verificationURL":url}, YES);
        } completion:completion];
    }
}

- (void)acquireXBLToken:(NSString *)accessToken callback:(Callback)callback {
    [self reportProgress:localize(@"login.msa.progress.acquireXBLToken", nil) callback:callback];
    [self requestXboxTicket:@[[NSString stringWithFormat:@"d=%@", accessToken], accessToken] index:0 callback:callback];
}

- (void)requestXboxTicket:(NSArray<NSString *> *)tickets index:(NSUInteger)index callback:(Callback)callback {
    if (index >= tickets.count) {
        [self reportError:nil callback:callback];
        return;
    }
    NSDictionary *body = @{@"Properties":@{@"AuthMethod":@"RPS", @"SiteName":@"user.auth.xboxlive.com", @"RpsTicket":tickets[index]}, @"RelyingParty":@"http://auth.xboxlive.com", @"TokenType":@"JWT"};
    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://user.auth.xboxlive.com/user/authenticate" parameters:body headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        NSString *xbl = [response[@"Token"] isKindOfClass:NSString.class] ? response[@"Token"] : nil;
        if (!xbl) {
            [self requestXboxTicket:tickets index:index + 1 callback:callback];
            return;
        }
        [self acquireXboxXSTS:xbl callback:^(NSString *gamertag, NSString *xuid, NSString *avatar, NSError *error) {
            if (error || !xuid.length) {
                [self reportError:error callback:callback];
                return;
            }
            self.authData[@"xboxGamertag"] = gamertag;
            if (avatar.length) {
                self.authData[@"profilePicURL"] = [avatar stringByAppendingFormat:@"%@h=120&w=120", [avatar containsString:@"?"] ? @"&" : @"?"];
            }
            self.authData[@"xuid"] = xuid;
            [self acquireMinecraftXSTS:xbl completion:^(NSString *minecraftXsts, NSString *minecraftUhs, NSError *minecraftError) {
                if (minecraftError || !minecraftXsts.length || !minecraftUhs.length) {
                    [self reportError:minecraftError callback:callback];
                    return;
                }
                self.authData[@"xuid"] = minecraftUhs;
                [self acquireMinecraftToken:minecraftUhs xstsToken:minecraftXsts callback:callback];
            }];
        }];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        if (index + 1 < tickets.count) {
            [self requestXboxTicket:tickets index:index + 1 callback:callback];
        } else {
            [self reportError:error callback:callback];
        }
    }];
}

- (void)requestXSTS:(NSString *)party xboxToken:(NSString *)xboxToken completion:(void (^)(NSString *, NSString *, NSError *))completion {
    NSDictionary *body = @{@"Properties":@{@"SandboxId":@"RETAIL", @"UserTokens":@[xboxToken]}, @"RelyingParty":party, @"TokenType":@"JWT"};
    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://xsts.auth.xboxlive.com/xsts/authorize" parameters:body headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        NSString *token = [response[@"Token"] isKindOfClass:NSString.class] ? response[@"Token"] : nil;
        NSString *uhs = response[@"DisplayClaims"][@"xui"][0][@"uhs"];
        completion(token, [uhs isKindOfClass:NSString.class] ? uhs : nil, nil);
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        completion(nil, nil, error);
    }];
}

- (void)acquireXboxXSTS:(NSString *)xboxToken callback:(void (^)(NSString *, NSString *, NSString *, NSError *))callback {
    [self reportProgress:localize(@"login.msa.progress.acquireXboxProfile", nil) callback:^(id status, BOOL success) { if (status) callback(status, nil, nil, nil); }];
    [self requestXSTS:@"http://xboxlive.com" xboxToken:xboxToken completion:^(NSString *token, NSString *uhs, NSError *error) {
        if (error || !token.length || !uhs.length) {
            callback(nil, nil, nil, error);
            return;
        }
        NSDictionary *headers = @{@"x-xbl-contract-version":@"2", @"Authorization":[NSString stringWithFormat:@"XBL3.0 x=%@;%@", uhs, token]};
        AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
        [manager GET:@"https://profile.xboxlive.com/users/me/profile/settings?settings=PublicGamerpic,Gamertag" parameters:nil headers:headers progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
            NSArray *settings = response[@"profileUsers"][0][@"settings"];
            if (settings.count < 2) {
                callback(nil, nil, nil, [NSError errorWithDomain:@"com.cmc.launcher.xbox" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Xbox profile response is incomplete."}]);
                return;
            }
            callback(settings[1][@"value"], uhs, settings[0][@"value"], nil);
        } failure:^(NSURLSessionDataTask *task, NSError *profileError) {
            callback(nil, nil, nil, profileError);
        }];
    }];
}

- (void)acquireMinecraftXSTS:(NSString *)xboxToken completion:(void (^)(NSString *, NSString *, NSError *))completion {
    [self requestXSTS:@"rp://api.minecraftservices.com/" xboxToken:xboxToken completion:completion];
}

- (void)acquireMinecraftToken:(NSString *)uhs xstsToken:(NSString *)xsts callback:(Callback)callback {
    [self reportProgress:localize(@"login.msa.progress.acquireMCToken", nil) callback:callback];
    NSDictionary *body = @{@"identityToken":[NSString stringWithFormat:@"XBL3.0 x=%@;%@", uhs, xsts]};
    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://api.minecraftservices.com/authentication/login_with_xbox" parameters:body headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        NSString *token = [response[@"access_token"] isKindOfClass:NSString.class] ? response[@"access_token"] : nil;
        if (!token.length) {
            [self reportError:nil callback:callback];
            return;
        }
        self.authData[@"accessToken"] = token;
        self.authData[@"expiresAt"] = @((long)[NSDate.date timeIntervalSince1970] + MAX(60, [response[@"expires_in"] longValue]));
        [self checkMCProfile:token callback:callback];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        [self reportError:error callback:callback];
    }];
}

- (void)checkMCProfile:(NSString *)token callback:(Callback)callback {
    [self reportProgress:localize(@"login.msa.progress.checkMCProfile", nil) callback:callback];
    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    [manager.requestSerializer setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    [manager GET:@"https://api.minecraftservices.com/minecraft/profile" parameters:nil headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *profile) {
        NSString *uuid = [profile[@"id"] isKindOfClass:NSString.class] ? profile[@"id"] : nil;
        if (uuid.length != 32) {
            [self reportError:nil callback:callback];
            return;
        }
        self.authData[@"profileId"] = [NSString stringWithFormat:@"%@-%@-%@-%@-%@", [uuid substringWithRange:NSMakeRange(0, 8)], [uuid substringWithRange:NSMakeRange(8, 4)], [uuid substringWithRange:NSMakeRange(12, 4)], [uuid substringWithRange:NSMakeRange(16, 4)], [uuid substringWithRange:NSMakeRange(20, 12)]];
        self.authData[@"profilePicURL"] = [NSString stringWithFormat:@"https://mc-heads.net/head/%@/120", self.authData[@"profileId"]];
        self.authData[@"username"] = profile[@"name"];
        if ([self saveChanges]) {
            dispatch_async(dispatch_get_main_queue(), ^{ callback(nil, YES); });
        } else {
            [self reportError:nil callback:callback];
        }
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        NSData *bodyData = error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey];
        NSDictionary *details = bodyData ? [NSJSONSerialization JSONObjectWithData:bodyData options:0 error:nil] : nil;
        if ([details[@"error"] isEqualToString:@"NOT_FOUND"]) {
            self.authData[@"profileId"] = @"00000000-0000-0000-0000-000000000000";
            self.authData[@"username"] = [NSString stringWithFormat:@"Demo.%@", self.authData[@"xboxGamertag"] ?: @"Player"];
            if ([self saveChanges]) {
                dispatch_async(dispatch_get_main_queue(), ^{ callback(@"DEMO", YES); callback(nil, YES); });
            } else {
                [self reportError:nil callback:callback];
            }
        } else {
            [self reportError:error callback:callback];
        }
    }];
}

- (void)loginWithCallback:(Callback)callback {
    [self acquireAccessToken:nil refresh:NO callback:callback];
}

- (void)cancelLogin {
    [self.oauthSession cancel];
    self.oauthSession = nil;
}

- (void)refreshTokenWithCallback:(Callback)callback {
    NSDictionary *stored = self.tokenData;
    NSString *refresh = [stored[@"refreshToken"] isKindOfClass:NSString.class] ? stored[@"refreshToken"] : nil;
    if (!refresh.length || ![self.authData[@"expiresAt"] respondsToSelector:@selector(doubleValue)]) {
        [self reportError:nil callback:callback];
        return;
    }
    if (NSDate.date.timeIntervalSince1970 >= [self.authData[@"expiresAt"] doubleValue]) {
        [self acquireAccessToken:refresh refresh:YES callback:callback];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ callback(nil, YES); });
    }
}

- (BOOL)saveChanges {
    NSString *xuid = [self.authData[@"xuid"] isKindOfClass:NSString.class] ? self.authData[@"xuid"] : nil;
    NSString *access = [self.authData[@"accessToken"] isKindOfClass:NSString.class] ? self.authData[@"accessToken"] : nil;
    NSString *refresh = [self.authData[@"msaRefreshToken"] isKindOfClass:NSString.class] ? self.authData[@"msaRefreshToken"] : nil;
    if (!xuid.length || !access.length || !refresh.length || ![self setAccessToken:access refreshToken:refresh]) {
        showDialog(localize(@"Error", nil), @"Unable to securely save the Microsoft account tokens.");
        return NO;
    }
    [self.authData removeObjectsForKeys:@[@"accessToken", @"msaRefreshToken", @"input"]];
    return [super saveChanges];
}

+ (NSDictionary *)keychainQueryForKey:(NSString *)profile extraInfo:(NSDictionary *)extra {
    NSMutableDictionary *query = @{
        (id)kSecClass:(id)kSecClassGenericPassword,
        (id)kSecAttrService:@"AccountToken",
        (id)kSecAttrAccount:profile ?: @""
    }.mutableCopy;
    if (extra) [query addEntriesFromDictionary:extra];
    return query;
}

+ (NSDictionary *)tokenDataOfProfile:(NSString *)profile {
    if (!profile.length) return nil;
    NSDictionary *query = [self keychainQueryForKey:profile extraInfo:@{
        (id)kSecMatchLimit:(id)kSecMatchLimitOne,
        (id)kSecReturnData:(id)kCFBooleanTrue
    }];
    CFTypeRef raw = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &raw) != errSecSuccess || !raw) return nil;
    NSData *data = CFBridgingRelease(raw);
    NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSString.class, nil];
    return [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:nil];
}

+ (void)clearTokenDataOfProfile:(NSString *)profile {
    if (profile.length) SecItemDelete((__bridge CFDictionaryRef)[self keychainQueryForKey:profile extraInfo:nil]);
}

- (BOOL)setAccessToken:(NSString *)accessToken refreshToken:(NSString *)refreshToken {
    NSString *xuid = [self.authData[@"xuid"] isKindOfClass:NSString.class] ? self.authData[@"xuid"] : nil;
    if (!xuid.length || !accessToken.length || !refreshToken.length) return NO;
    NSError *archiveError = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:@{@"accessToken":accessToken,@"refreshToken":refreshToken} requiringSecureCoding:YES error:&archiveError];
    if (!data || archiveError) return NO;
    NSDictionary *deleteQuery = [self.class keychainQueryForKey:xuid extraInfo:nil];
    SecItemDelete((__bridge CFDictionaryRef)deleteQuery);
    NSDictionary *addQuery = [self.class keychainQueryForKey:xuid extraInfo:@{(id)kSecAttrAccessible:(id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly,(id)kSecValueData:data}];
    return SecItemAdd((__bridge CFDictionaryRef)addQuery, NULL) == errSecSuccess;
}

- (NSDictionary *)tokenData {
    return [MicrosoftAuthenticator tokenDataOfProfile:self.authData[@"xuid"]];
}

@end