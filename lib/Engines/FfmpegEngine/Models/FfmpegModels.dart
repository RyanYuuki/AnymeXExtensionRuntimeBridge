class FfmpegReturnCode {
  static const int success = 0;
  static const int cancel = 255;

  final int value;

  const FfmpegReturnCode(this.value);

  bool get isSuccess => value == success;
  bool get isCancel => value == cancel;
  bool get isError => !isSuccess && !isCancel;

  @override
  String toString() => value.toString();
}

class FfmpegStatistics {
  final int sessionId;
  final int videoFrameNumber;
  final double videoFps;
  final double videoQuality;
  final int size;
  final double timeMs;
  final double bitrate;
  final double speed;

  const FfmpegStatistics({
    required this.sessionId,
    this.videoFrameNumber = 0,
    this.videoFps = 0,
    this.videoQuality = 0,
    this.size = 0,
    this.timeMs = 0,
    this.bitrate = 0,
    this.speed = 0,
  });

  factory FfmpegStatistics.fromJson(Map<String, dynamic> json) {
    return FfmpegStatistics(
      sessionId: (json['sessionId'] as num?)?.toInt() ?? 0,
      videoFrameNumber: (json['videoFrameNumber'] as num?)?.toInt() ?? 0,
      videoFps: (json['videoFps'] as num?)?.toDouble() ?? 0,
      videoQuality: (json['videoQuality'] as num?)?.toDouble() ?? 0,
      size: (json['size'] as num?)?.toInt() ?? 0,
      timeMs: (json['time'] as num?)?.toDouble() ?? 0,
      bitrate: (json['bitrate'] as num?)?.toDouble() ?? 0,
      speed: (json['speed'] as num?)?.toDouble() ?? 0,
    );
  }
}

class FfmpegResult {
  final int sessionId;
  final FfmpegReturnCode returnCode;
  final String output;
  final String? failStackTrace;
  final int durationMs;

  const FfmpegResult({
    required this.sessionId,
    required this.returnCode,
    this.output = '',
    this.failStackTrace,
    this.durationMs = 0,
  });

  bool get isSuccess => returnCode.isSuccess;
  bool get isCancelled => returnCode.isCancel;
}
