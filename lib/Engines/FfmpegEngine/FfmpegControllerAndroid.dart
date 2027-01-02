import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'FfmpegController.dart';
import 'Models/FfmpegModels.dart';

typedef _ExecNative = Int Function(Int argc, Pointer<Pointer<Utf8>> argv);
typedef _ExecDart = int Function(int argc, Pointer<Pointer<Utf8>> argv);

typedef _CancelAllNative = Void Function();
typedef _CancelAllDart = void Function();

typedef _GetVersionNative = Pointer<Utf8> Function();

class FfmpegControllerAndroid implements FfmpegController {
  final String libDir;

  final List<DynamicLibrary> _loadedLibs = [];
  bool _initialized = false;
  bool _cancelled = false;
  int _nextSessionId = 1;

  late final _CancelAllDart _cancelAllSessions;

  static List<String> _androidLoadOrder() {
    final isArmv7 = Abi.current() == Abi.androidArm;
    if (isArmv7) {
      return const [
        'libavutil_neon.so',
        'libswresample_neon.so',
        'libswscale_neon.so',
        'libavcodec_neon.so',
        'libavformat_neon.so',
        'libavfilter_neon.so',
        'libavdevice_neon.so',
        'libffmpegkit_armv7a_neon.so',
      ];
    }
    return const [
      'libavutil.so',
      'libswresample.so',
      'libswscale.so',
      'libavcodec.so',
      'libavformat.so',
      'libavfilter.so',
      'libavdevice.so',
      'libffmpegkit.so',
    ];
  }

  FfmpegControllerAndroid({required this.libDir});

  void _ensureLoaded() {
    if (_initialized) return;
    for (final name in _androidLoadOrder()) {
      final fullPath = p.join(libDir, name);
      if (!File(fullPath).existsSync()) {
        throw StateError('Missing Android FFmpegKit library: $fullPath');
      }
      _loadedLibs.add(DynamicLibrary.open(fullPath));
    }
    final mainLib = _loadedLibs.last;
    _cancelAllSessions =
        mainLib.lookupFunction<_CancelAllNative, _CancelAllDart>(
          'cancelAllSessions',
        );
    _initialized = true;
  }

  @override
  Future<FfmpegResult> execute(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  }) async {
    _ensureLoaded();
    _cancelled = false;
    final sessionId = _nextSessionId++;
    onSessionStarted?.call(sessionId);

    File? progressFile;
    Timer? pollTimer;
    final finalArgs = List<String>.from(arguments);

    if (onStatistics != null && !finalArgs.contains('-progress')) {
      progressFile = File(
        p.join(
          Directory.systemTemp.path,
          'anymex_ffk_progress_$sessionId.txt',
        ),
      );
      finalArgs.insertAll(0, ['-progress', progressFile.path, '-nostats']);
      pollTimer = Timer.periodic(
        const Duration(milliseconds: 150),
        (_) => _pollProgressFile(progressFile!, sessionId, onStatistics),
      );
    }

    final sw = Stopwatch()..start();
    try {
      final rc = await _runInIsolate(
        libDir: libDir,
        isProbe: false,
        argvList: ['ffmpeg', ...finalArgs],
      );
      final resolvedRc = _cancelled ? FfmpegReturnCode.cancel : rc;
      return FfmpegResult(
        sessionId: sessionId,
        returnCode: FfmpegReturnCode(resolvedRc),
        durationMs: sw.elapsedMilliseconds,
      );
    } finally {
      pollTimer?.cancel();
      if (progressFile != null) {
        try {
          if (await progressFile.exists()) await progressFile.delete();
        } catch (_) {}
      }
    }
  }

  void _pollProgressFile(
    File file,
    int sessionId,
    FfmpegStatisticsCallback onStatistics,
  ) {
    if (!file.existsSync()) return;
    try {
      final content = file.readAsStringSync();
      int frame = 0;
      double fps = 0;
      int size = 0;
      double timeMs = 0;
      double speed = 0;
      bool hasData = false;
      for (final rawLine in const LineSplitter().convert(content)) {
        final eq = rawLine.indexOf('=');
        if (eq <= 0) continue;
        final key = rawLine.substring(0, eq).trim();
        final value = rawLine.substring(eq + 1).trim();
        switch (key) {
          case 'frame':
            frame = int.tryParse(value) ?? frame;
            hasData = true;
            break;
          case 'fps':
            fps = double.tryParse(value) ?? fps;
            break;
          case 'total_size':
            size = int.tryParse(value) ?? size;
            break;
          case 'out_time_us':
            final us = double.tryParse(value);
            if (us != null && us >= 0) {
              timeMs = us / 1000.0;
              hasData = true;
            }
            break;
          case 'speed':
            speed = double.tryParse(value.replaceAll('x', '')) ?? speed;
            break;
        }
      }
      if (hasData) {
        onStatistics(
          FfmpegStatistics(
            sessionId: sessionId,
            videoFrameNumber: frame,
            videoFps: fps,
            size: size,
            timeMs: timeMs,
            speed: speed,
          ),
        );
      }
    } catch (_) {}
  }

  @override
  Future<FfmpegResult> executeFFprobe(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
  }) async {
    _ensureLoaded();
    final sessionId = _nextSessionId++;
    final sw = Stopwatch()..start();
    final rc = await _runInIsolate(
      libDir: libDir,
      isProbe: true,
      argvList: ['ffprobe', ...arguments],
    );
    return FfmpegResult(
      sessionId: sessionId,
      returnCode: FfmpegReturnCode(rc),
      durationMs: sw.elapsedMilliseconds,
    );
  }

  @override
  Future<void> cancel([int? sessionId]) async {
    _cancelled = true;
    if (!_initialized) return;
    _cancelAllSessions();
  }

  @override
  Future<Map<String, dynamic>?> getMediaInformation(
    String path, {
    int timeoutMs = 10000,
  }) async {
    _ensureLoaded();
    final outFile = File(
      p.join(
        Directory.systemTemp.path,
        'anymex_ffk_probe_${DateTime.now().microsecondsSinceEpoch}.json',
      ),
    );
    try {
      final res = await executeFFprobe([
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        '-show_chapters',
        '-o',
        outFile.path,
        path,
      ]);
      if (!res.isSuccess || !await outFile.exists()) return null;
      final raw = await outFile.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      try {
        if (await outFile.exists()) await outFile.delete();
      } catch (_) {}
    }
  }

  @override
  Future<String?> getFfmpegVersion() async {
    _ensureLoaded();
    final mainLib = _loadedLibs.last;
    try {
      final fn = mainLib.lookup<NativeFunction<_GetVersionNative>>(
        'Java_com_antonkarpenko_ffmpegkit_FFmpegKitConfig_getNativeFFmpegVersion',
      );
      return fn != nullptr ? 'android-min' : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> getPackageName() async => 'min';

  static Future<int> _runInIsolate({
    required String libDir,
    required bool isProbe,
    required List<String> argvList,
  }) {
    final isArmv7 = Abi.current() == Abi.androidArm;
    final libName =
        isArmv7 ? 'libffmpegkit_armv7a_neon.so' : 'libffmpegkit.so';
    final libPath = p.join(libDir, libName);
    final fnName = isProbe ? 'ffprobe_execute' : 'ffmpeg_execute';

    return Isolate.run(() {
      final lib = DynamicLibrary.open(libPath);
      final exec = lib.lookupFunction<_ExecNative, _ExecDart>(fnName);
      final argv = calloc<Pointer<Utf8>>(argvList.length);
      final allocated = <Pointer<Utf8>>[];
      try {
        for (var i = 0; i < argvList.length; i++) {
          final ptr = argvList[i].toNativeUtf8();
          allocated.add(ptr);
          argv[i] = ptr;
        }
        return exec(argvList.length, argv);
      } finally {
        for (final ptr in allocated) {
          calloc.free(ptr);
        }
        calloc.free(argv);
      }
    });
  }
}
