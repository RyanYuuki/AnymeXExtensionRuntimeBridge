#import <FlutterMacOS/FlutterMacOS.h>

NS_ASSUME_NONNULL_BEGIN

@interface FfmpegKitBridgeMac : NSObject
- (void)attachToRegistrar:(id<FlutterPluginRegistrar>)registrar;
- (void)detach;
@end

NS_ASSUME_NONNULL_END
