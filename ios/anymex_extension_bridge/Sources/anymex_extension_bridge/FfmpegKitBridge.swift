import Flutter
#if canImport(ffmpegkit)
import ffmpegkit
#endif

final class FfmpegKitBridge: NSObject {
  private var channel: FlutterMethodChannel?
  #if canImport(ffmpegkit)
  private let lock = NSLock()
  private var sessionWaiters: [Int: FlutterResult] = [:]
  private var completedResults: [Int: [String: Any]] = [:]
  #endif

  func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anymex_extension_bridge/ffmpegkit",
      binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler(handle)
    self.channel = channel
  }

  func detach() {
    channel?.setMethodCallHandler(nil)
    channel = nil
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    #if canImport(ffmpegkit)
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "load":
      result(nil)

    case "execute":
      guard let cmdArgs = args["arguments"] as? [String] else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing 'arguments'", details: nil))
        return
      }
      var sessionId = 0
      let session = FFmpegKit.execute(
        withArgumentsAsync: cmdArgs,
        withCompleteCallback: { [weak self] completed in
          guard let self, let completed else { return }
          let sid = Int(completed.getSessionId())
          let payload: [String: Any] = [
            "sessionId": sid,
            "returnCode": Int(completed.getReturnCode()?.getValue() ?? -1),
            "output": completed.getAllLogsAsString(withTimeout: 2000) ?? "",
            "failStackTrace": completed.getFailStackTrace() ?? "",
            "durationMs": Int(completed.getDuration()),
          ]
          self.finishSession(sid, payload: payload)
        },
        withLogCallback: { [weak self] log in
          guard let self, let log else { return }
          let sid = Int(log.getSessionId())
          let message = log.getMessage() ?? ""
          DispatchQueue.main.async {
            self.channel?.invokeMethod("onLog", arguments: [
              "sessionId": sid,
              "message": message,
            ])
          }
        },
        withStatisticsCallback: { [weak self] stats in
          guard let self, let stats else { return }
          let sid = Int(stats.getSessionId())
          let payload: [String: Any] = [
            "sessionId": sid,
            "videoFrameNumber": Int(stats.getVideoFrameNumber()),
            "videoFps": Double(stats.getVideoFps()),
            "videoQuality": Double(stats.getVideoQuality()),
            "size": Int(stats.getSize()),
            "time": stats.getTime(),
            "bitrate": stats.getBitrate(),
            "speed": stats.getSpeed(),
          ]
          DispatchQueue.main.async {
            self.channel?.invokeMethod("onStatistics", arguments: payload)
          }
        })
      sessionId = Int(session?.getSessionId() ?? 0)
      result(["sessionId": sessionId])

    case "waitForSession":
      guard let sid = args["sessionId"] as? Int else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing 'sessionId'", details: nil))
        return
      }
      lock.lock()
      if let done = completedResults.removeValue(forKey: sid) {
        lock.unlock()
        result(done)
        return
      }
      sessionWaiters[sid] = result
      lock.unlock()

    case "executeFFprobe":
      guard let cmdArgs = args["arguments"] as? [String] else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing 'arguments'", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let session = FFprobeKit.execute(withArguments: cmdArgs)
        let payload: [String: Any] = [
          "sessionId": Int(session?.getSessionId() ?? 0),
          "returnCode": Int(session?.getReturnCode()?.getValue() ?? -1),
          "output": session?.getAllLogsAsString(withTimeout: 2000) ?? "",
          "failStackTrace": session?.getFailStackTrace() ?? "",
          "durationMs": Int(session?.getDuration() ?? 0),
        ]
        DispatchQueue.main.async {
          result(payload)
        }
      }

    case "cancel":
      if let sid = args["sessionId"] as? Int {
        FFmpegKit.cancel(sid)
      } else {
        FFmpegKit.cancel()
      }
      result(nil)

    case "getMediaInformation":
      guard let path = args["path"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing 'path'", details: nil))
        return
      }
      let timeoutMs = args["timeoutMs"] as? Int ?? 10000
      DispatchQueue.global(qos: .userInitiated).async {
        let session = FFprobeKit.getMediaInformation(path, withTimeout: Int32(timeoutMs))
        let props = session?.getMediaInformation()?.getAllProperties()
        DispatchQueue.main.async {
          result(props)
        }
      }

    case "getFfmpegVersion":
      result(FFmpegKitConfig.getFFmpegVersion())

    default:
      result(FlutterMethodNotImplemented)
    }
    #else
    result(FlutterError(code: "UNAVAILABLE", message: "FFmpegKit XCFrameworks are not linked in this build", details: nil))
    #endif
  }

  #if canImport(ffmpegkit)
  private func finishSession(_ sessionId: Int, payload: [String: Any]) {
    lock.lock()
    let waiter = sessionWaiters.removeValue(forKey: sessionId)
    if waiter == nil {
      completedResults[sessionId] = payload
    }
    lock.unlock()
    if let waiter {
      DispatchQueue.main.async {
        waiter(payload)
      }
    }
  }
  #endif
}
