#import "FfmpegKitBridgeMac.h"
#import <dlfcn.h>
#import <objc/message.h>

@implementation FfmpegKitBridgeMac {
  FlutterMethodChannel *_channel;
  BOOL _loaded;
  NSMutableDictionary<NSNumber *, FlutterResult> *_sessionWaiters;
  NSMutableDictionary<NSNumber *, NSDictionary *> *_completedResults;
  NSLock *_lock;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _sessionWaiters = [NSMutableDictionary dictionary];
    _completedResults = [NSMutableDictionary dictionary];
    _lock = [[NSLock alloc] init];
  }
  return self;
}

- (void)attachToRegistrar:(id<FlutterPluginRegistrar>)registrar {
  _channel = [FlutterMethodChannel
      methodChannelWithName:@"anymex_extension_bridge/ffmpegkit"
            binaryMessenger:[registrar messenger]];
  __weak typeof(self) weakSelf = self;
  [_channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
    [weakSelf handleMethodCall:call result:result];
  }];
}

- (void)detach {
  [_channel setMethodCallHandler:nil];
  _channel = nil;
}

- (BOOL)loadFrameworksFromDir:(NSString *)dir error:(NSString **)errorOut {
  if (_loaded) return YES;

  NSArray<NSString *> *order = @[
    @"libavutil",
    @"libswresample",
    @"libswscale",
    @"libavcodec",
    @"libavformat",
    @"libavfilter",
    @"libavdevice",
    @"ffmpegkit",
  ];

  for (NSString *name in order) {
    NSString *fwPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.framework/Versions/A/%@", name, name]];
    if (![[NSFileManager defaultManager] fileExistsAtPath:fwPath]) {
      if (errorOut) *errorOut = [NSString stringWithFormat:@"Missing framework binary: %@", fwPath];
      return NO;
    }
    void *handle = dlopen(fwPath.UTF8String, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
      if (errorOut) *errorOut = [NSString stringWithFormat:@"dlopen failed for %@: %s", name, dlerror()];
      return NO;
    }
  }

  _loaded = YES;
  return YES;
}

- (NSDictionary *)serializeSession:(id)session {
  if (!session) {
    return @{@"sessionId": @0, @"returnCode": @(-1), @"output": @"", @"durationMs": @0};
  }
  long sid = ((long (*)(id, SEL))objc_msgSend)(session, NSSelectorFromString(@"getSessionId"));
  long duration = ((long (*)(id, SEL))objc_msgSend)(session, NSSelectorFromString(@"getDuration"));
  id rcObj = ((id (*)(id, SEL))objc_msgSend)(session, NSSelectorFromString(@"getReturnCode"));
  int rc = rcObj ? ((int (*)(id, SEL))objc_msgSend)(rcObj, NSSelectorFromString(@"getValue")) : -1;
  NSString *output = ((NSString *(*)(id, SEL, int))objc_msgSend)(
      session, NSSelectorFromString(@"getAllLogsAsStringWithTimeout:"), 2000) ?: @"";
  NSString *trace = ((NSString *(*)(id, SEL))objc_msgSend)(
      session, NSSelectorFromString(@"getFailStackTrace")) ?: @"";
  return @{
    @"sessionId": @(sid),
    @"returnCode": @(rc),
    @"output": output,
    @"failStackTrace": trace,
    @"durationMs": @(duration),
  };
}

- (void)finishSession:(NSNumber *)sid payload:(NSDictionary *)payload {
  [_lock lock];
  FlutterResult waiter = _sessionWaiters[sid];
  if (waiter) {
    [_sessionWaiters removeObjectForKey:sid];
  } else {
    _completedResults[sid] = payload;
  }
  [_lock unlock];
  if (waiter) {
    dispatch_async(dispatch_get_main_queue(), ^{
      waiter(payload);
    });
  }
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : @{};

  if ([call.method isEqualToString:@"load"]) {
    NSString *dir = args[@"frameworksDir"];
    if (![dir isKindOfClass:[NSString class]] || dir.length == 0) {
      result([FlutterError errorWithCode:@"INVALID_ARGS" message:@"Missing 'frameworksDir'" details:nil]);
      return;
    }
    NSString *err = nil;
    if (![self loadFrameworksFromDir:dir error:&err]) {
      result([FlutterError errorWithCode:@"LOAD_FAILED" message:err details:nil]);
      return;
    }
    result(nil);
    return;
  }

  if (!_loaded) {
    result([FlutterError errorWithCode:@"NOT_LOADED" message:@"FFmpegKit frameworks not loaded" details:nil]);
    return;
  }

  Class ffmpegKit = NSClassFromString(@"FFmpegKit");
  Class ffprobeKit = NSClassFromString(@"FFprobeKit");
  Class ffmpegConfig = NSClassFromString(@"FFmpegKitConfig");

  if ([call.method isEqualToString:@"execute"]) {
    NSArray *cmdArgs = args[@"arguments"];
    if (![cmdArgs isKindOfClass:[NSArray class]] || !ffmpegKit) {
      result([FlutterError errorWithCode:@"INVALID_ARGS" message:@"Invalid arguments or missing FFmpegKit" details:nil]);
      return;
    }
    __weak typeof(self) weakSelf = self;
    void (^completeBlock)(id) = ^(id completed) {
      __strong typeof(self) strongSelf = weakSelf;
      if (!strongSelf || !completed) return;
      NSDictionary *payload = [strongSelf serializeSession:completed];
      [strongSelf finishSession:payload[@"sessionId"] payload:payload];
    };
    void (^logBlock)(id) = ^(id log) {
      __strong typeof(self) strongSelf = weakSelf;
      if (!strongSelf || !log) return;
      long sid = ((long (*)(id, SEL))objc_msgSend)(log, NSSelectorFromString(@"getSessionId"));
      NSString *msg = ((NSString *(*)(id, SEL))objc_msgSend)(log, NSSelectorFromString(@"getMessage")) ?: @"";
      dispatch_async(dispatch_get_main_queue(), ^{
        [strongSelf->_channel invokeMethod:@"onLog" arguments:@{@"sessionId": @(sid), @"message": msg}];
      });
    };
    void (^statsBlock)(id) = ^(id stats) {
      __strong typeof(self) strongSelf = weakSelf;
      if (!strongSelf || !stats) return;
      long sid = ((long (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getSessionId"));
      int frame = ((int (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getVideoFrameNumber"));
      float fps = ((float (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getVideoFps"));
      float quality = ((float (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getVideoQuality"));
      long size = ((long (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getSize"));
      double timeMs = ((double (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getTime"));
      double bitrate = ((double (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getBitrate"));
      double speed = ((double (*)(id, SEL))objc_msgSend)(stats, NSSelectorFromString(@"getSpeed"));
      dispatch_async(dispatch_get_main_queue(), ^{
        [strongSelf->_channel invokeMethod:@"onStatistics" arguments:@{
          @"sessionId": @(sid),
          @"videoFrameNumber": @(frame),
          @"videoFps": @(fps),
          @"videoQuality": @(quality),
          @"size": @(size),
          @"time": @(timeMs),
          @"bitrate": @(bitrate),
          @"speed": @(speed),
        }];
      });
    };

    SEL sel = NSSelectorFromString(@"executeWithArgumentsAsync:withCompleteCallback:withLogCallback:withStatisticsCallback:");
    id session = ((id (*)(id, SEL, NSArray *, id, id, id))objc_msgSend)(ffmpegKit, sel, cmdArgs, completeBlock, logBlock, statsBlock);
    long sid = session ? ((long (*)(id, SEL))objc_msgSend)(session, NSSelectorFromString(@"getSessionId")) : 0;
    result(@{@"sessionId": @(sid)});
    return;
  }

  if ([call.method isEqualToString:@"waitForSession"]) {
    NSNumber *sid = args[@"sessionId"];
    if (![sid isKindOfClass:[NSNumber class]]) {
      result([FlutterError errorWithCode:@"INVALID_ARGS" message:@"Missing 'sessionId'" details:nil]);
      return;
    }
    [_lock lock];
    NSDictionary *done = _completedResults[sid];
    if (done) {
      [_completedResults removeObjectForKey:sid];
      [_lock unlock];
      result(done);
      return;
    }
    _sessionWaiters[sid] = [result copy];
    [_lock unlock];
    return;
  }

  if ([call.method isEqualToString:@"executeFFprobe"]) {
    NSArray *cmdArgs = args[@"arguments"];
    if (![cmdArgs isKindOfClass:[NSArray class]] || !ffprobeKit) {
      result([FlutterError errorWithCode:@"INVALID_ARGS" message:@"Invalid arguments or missing FFprobeKit" details:nil]);
      return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      SEL sel = NSSelectorFromString(@"executeWithArguments:");
      id session = ((id (*)(id, SEL, NSArray *))objc_msgSend)(ffprobeKit, sel, cmdArgs);
      NSDictionary *payload = [self serializeSession:session];
      dispatch_async(dispatch_get_main_queue(), ^{
        result(payload);
      });
    });
    return;
  }

  if ([call.method isEqualToString:@"cancel"]) {
    if (ffmpegKit) {
      NSNumber *sid = args[@"sessionId"];
      if ([sid isKindOfClass:[NSNumber class]]) {
        ((void (*)(id, SEL, long))objc_msgSend)(ffmpegKit, NSSelectorFromString(@"cancel:"), sid.longValue);
      } else {
        ((void (*)(id, SEL))objc_msgSend)(ffmpegKit, NSSelectorFromString(@"cancel"));
      }
    }
    result(nil);
    return;
  }

  if ([call.method isEqualToString:@"getMediaInformation"]) {
    NSString *path = args[@"path"];
    if (![path isKindOfClass:[NSString class]] || !ffprobeKit) {
      result([FlutterError errorWithCode:@"INVALID_ARGS" message:@"Missing 'path' or FFprobeKit" details:nil]);
      return;
    }
    int timeoutMs = [args[@"timeoutMs"] isKindOfClass:[NSNumber class]] ? [args[@"timeoutMs"] intValue] : 10000;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      SEL sel = NSSelectorFromString(@"getMediaInformation:withTimeout:");
      id session = ((id (*)(id, SEL, NSString *, int))objc_msgSend)(ffprobeKit, sel, path, timeoutMs);
      id info = session ? ((id (*)(id, SEL))objc_msgSend)(session, NSSelectorFromString(@"getMediaInformation")) : nil;
      NSDictionary *props = info ? ((NSDictionary *(*)(id, SEL))objc_msgSend)(info, NSSelectorFromString(@"getAllProperties")) : nil;
      dispatch_async(dispatch_get_main_queue(), ^{
        result(props);
      });
    });
    return;
  }

  if ([call.method isEqualToString:@"getFfmpegVersion"]) {
    NSString *ver = ffmpegConfig ? ((NSString *(*)(id, SEL))objc_msgSend)(ffmpegConfig, NSSelectorFromString(@"getFFmpegVersion")) : nil;
    result(ver);
    return;
  }

  result(FlutterMethodNotImplemented);
}

@end
