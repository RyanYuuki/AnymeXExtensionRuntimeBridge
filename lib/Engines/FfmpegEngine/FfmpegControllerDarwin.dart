import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'FfmpegController.dart';
import 'Models/FfmpegModels.dart';

class FfmpegControllerDarwin implements FfmpegController {
  static const MethodChannel _channel = MethodChannel(
    'anymex_extension_bridge/ffmpegkit',
  );

  final String? frameworksDir;
  bool _handlerAttached = false;
  bool _initialized = false;

  final Map<int, FfmpegLogCallback> _logCallbacks = {};
  final Map<int, FfmpegStatisticsCallback> _statsCallbacks = {};

  FfmpegControllerDarwin({required this.frameworksDir});

  Future<void> _ensureReady() async {
    if (!_handlerAttached) {
      _channel.setMethodCallHandler(_handleNativeCall);
      _handlerAttached = true;
    }
    if (_initialized) return;
    if (frameworksDir != null && frameworksDir!.isNotEmpty) {
      await _channel.invokeMethod('load', {'frameworksDir': frameworksDir});
    }
    _initialized = true;
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    final args = call.arguments;
    if (args is! Map) return null;
    final sessionId = (args['sessionId'] as num?)?.toInt() ?? 0;

    switch (call.method) {
      case 'onLog':
        final cb = _logCallbacks[sessionId];
        final message = args['message'] as String?;
        if (cb != null && message != null) {
          cb(message);
        }
        break;
      case 'onStatistics':
        final cb = _statsCallbacks[sessionId];
        if (cb != null) {
          cb(
            FfmpegStatistics(
              sessionId: sessionId,
              videoFrameNumber: (args['videoFrameNumber'] as num?)?.toInt() ?? 0,
              videoFps: (args['videoFps'] as num?)?.toDouble() ?? 0,
              videoQuality: (args['videoQuality'] as num?)?.toDouble() ?? 0,
              size: (args['size'] as num?)?.toInt() ?? 0,
              timeMs: (args['time'] as num?)?.toDouble() ?? 0,
              bitrate: (args['bitrate'] as num?)?.toDouble() ?? 0,
              speed: (args['speed'] as num?)?.toDouble() ?? 0,
            ),
          );
        }
        break;
    }
    return null;
  }

  @override
  Future<FfmpegResult> execute(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  }) async {
    await _ensureReady();
    final created = await _channel.invokeMapMethod<String, dynamic>(
      'execute',
      {'arguments': arguments},
    );
    final sessionId = (created?['sessionId'] as num?)?.toInt() ?? 0;
    if (sessionId > 0) {
      onSessionStarted?.call(sessionId);
      if (onLog != null) _logCallbacks[sessionId] = onLog;
      if (onStatistics != null) _statsCallbacks[sessionId] = onStatistics;
    }

    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'waitForSession',
        {'sessionId': sessionId},
      );
      return _parseResult(sessionId, result);
    } finally {
      _logCallbacks.remove(sessionId);
      _statsCallbacks.remove(sessionId);
    }
  }

  @override
  Future<FfmpegResult> executeFFprobe(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
  }) async {
    await _ensureReady();
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'executeFFprobe',
      {'arguments': arguments},
    );
    final sessionId = (result?['sessionId'] as num?)?.toInt() ?? 0;
    final parsed = _parseResult(sessionId, result);
    if (onLog != null && parsed.output.isNotEmpty) {
      for (final line in const LineSplitter().convert(parsed.output)) {
        onLog(line);
      }
    }
    return parsed;
  }

  @override
  Future<void> cancel([int? sessionId]) async {
    if (!_initialized) return;
    await _channel.invokeMethod('cancel', {
      if (sessionId != null) 'sessionId': sessionId,
    });
  }

  @override
  Future<Map<String, dynamic>?> getMediaInformation(
    String path, {
    int timeoutMs = 10000,
  }) async {
    await _ensureReady();
    final raw = await _channel.invokeMethod<dynamic>(
      'getMediaInformation',
      {'path': path, 'timeoutMs': timeoutMs},
    );
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    }
    return null;
  }

  @override
  Future<String?> getFfmpegVersion() async {
    await _ensureReady();
    return _channel.invokeMethod<String>('getFfmpegVersion');
  }

  @override
  Future<String?> getPackageName() async => 'min';

  FfmpegResult _parseResult(int sessionId, Map<String, dynamic>? map) {
    final rc = (map?['returnCode'] as num?)?.toInt() ?? -1;
    final output = (map?['output'] as String?) ?? '';
    final failTrace = map?['failStackTrace'] as String?;
    final durationMs = (map?['durationMs'] as num?)?.toInt() ?? 0;
    return FfmpegResult(
      sessionId: sessionId,
      returnCode: FfmpegReturnCode(rc),
      output: output,
      failStackTrace: (failTrace?.isNotEmpty ?? false) ? failTrace : null,
      durationMs: durationMs,
    );
  }
}
