#import "AnymexExtensionRuntimeBridgePlugin.h"
#import "FfmpegKitBridgeMac.h"

@implementation AnymexExtensionRuntimeBridgePlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  FlutterMethodChannel* channel =
      [FlutterMethodChannel methodChannelWithName:@"anymex_extension_runtime_bridge"
                                  binaryMessenger:[registrar messenger]];
  AnymexExtensionRuntimeBridgePlugin* instance = [[AnymexExtensionRuntimeBridgePlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];

  static FfmpegKitBridgeMac* ffmpegBridge = nil;
  ffmpegBridge = [[FfmpegKitBridgeMac alloc] init];
  [ffmpegBridge attachToRegistrar:registrar];
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  if ([@"getPlatformVersion" isEqualToString:call.method]) {
    NSString* version = [@"macOS " stringByAppendingString:[[NSProcessInfo processInfo] operatingSystemVersionString]];
    result(version);
    return;
  }
  result(FlutterMethodNotImplemented);
}

@end

