import 'Models/FfmpegModels.dart';

typedef FfmpegLogCallback = void Function(String line);
typedef FfmpegStatisticsCallback = void Function(FfmpegStatistics stats);
typedef FfmpegSessionStartedCallback = void Function(int sessionId);

abstract class FfmpegController {
  Future<FfmpegResult> execute(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  });

  Future<FfmpegResult> executeFFprobe(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
  });

  Future<void> cancel([int? sessionId]);

  Future<Map<String, dynamic>?> getMediaInformation(
    String path, {
    int timeoutMs = 10000,
  });

  Future<String?> getFfmpegVersion();

  Future<String?> getPackageName();
}
