#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CMCDeviceCodeHandler)(NSString *userCode, NSURL *verificationURL);
typedef void (^CMCOAuthResult)(NSString * _Nullable access, NSString * _Nullable refresh, NSError * _Nullable error);

@interface CMCMicrosoftOAuth : NSObject
+ (NSString *)clientID;
- (void)startWithCode:(CMCDeviceCodeHandler)showCode completion:(CMCOAuthResult)completion;
- (void)refresh:(NSString *)refreshToken completion:(CMCOAuthResult)completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
