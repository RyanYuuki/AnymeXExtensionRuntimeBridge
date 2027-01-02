import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'FfmpegController.dart';
import 'Models/FfmpegModels.dart';

typedef _CreateSessionNative = Pointer<Utf8> Function(
  Pointer<Pointer<Utf8>> arguments,
  Int count,
);
typedef _CreateSessionDart = Pointer<Utf8> Function(
  Pointer<Pointer<Utf8>> arguments,
  int count,
);

typedef _SessionVoidNative = Void Function(Long sessionId);
typedef _SessionVoidDart = void Function(int sessionId);

typedef _SessionTimeoutVoidNative = Void Function(Long sessionId, Int timeout);
typedef _SessionTimeoutVoidDart = void Function(int sessionId, int timeout);

typedef _SessionIntNative = Int Function(Long sessionId);
typedef _SessionIntDart = int Function(int sessionId);

typedef _SessionLongNative = Long Function(Long sessionId);
typedef _SessionLongDart = int Function(int sessionId);

typedef _SessionStrNative = Pointer<Utf8> Function(Long sessionId);
typedef _SessionStrDart = Pointer<Utf8> Function(int sessionId);

typedef _SessionTimeoutStrNative = Pointer<Utf8> Function(
  Long sessionId,
  Int timeout,
);
typedef _SessionTimeoutStrDart = Pointer<Utf8> Function(
  int sessionId,
  int timeout,
);

typedef _VoidNative = Void Function();
typedef _VoidDart = void Function();

typedef _StrNative = Pointer<Utf8> Function();
typedef _StrDart = Pointer<Utf8> Function();

typedef _FreeNative = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

typedef _SetDllDirectoryWNative = Int32 Function(Pointer<Utf16> lpPathName);
typedef _SetDllDirectoryWDart = int Function(Pointer<Utf16> lpPathName);

class FfmpegControllerDesktop implements FfmpegController {
  final String libDir;

  final List<DynamicLibrary> _loadedLibs = [];
  bool _initialized = false;

  late final _CreateSessionDart _createFfmpegSession;
  late final _CreateSessionDart _createFfprobeSession;
  late final _CreateSessionDart _createMediaInfoSession;
  late final _SessionVoidDart _asyncFfmpegExecute;
  late final _SessionVoidDart _asyncFfprobeExecute;
  late final _SessionTimeoutVoidDart _mediaInfoExecute;
  late final _SessionIntDart _sessionGetState;
  late final _SessionIntDart _sessionGetReturnCode;
  late final _SessionLongDart _sessionGetDuration;
  late final _SessionStrDart _sessionGetFailStackTrace;
  late final _SessionTimeoutStrDart _sessionGetAllLogsAsString;
  late final _SessionStrDart _sessionGetStatisticsJson;
  late final _SessionStrDart _getMediaInfoJson;
  late final _VoidDart _cancelAll;
  late final _SessionVoidDart _cancelSession;
  late final _StrDart _getFfmpegVersion;
  late final _StrDart _getPackageName;
  late final _FreeDart _free;

  static const int _stateFailed = 2;
  static const int _stateCompleted = 3;

  static const List<String> _linuxLoadOrder = [
    'libavutil.so.61',
    'libswresample.so.7',
    'libswscale.so.10',
    'libavcodec.so.63',
    'libavformat.so.63',
    'libavfilter.so.12',
    'libavdevice.so.63',
    'libffmpegkit.so.5',
  ];

  static const List<String> _windowsPreloadOrder = [
    'libwinpthread-1.dll',
    'libgcc_s_seh-1.dll',
    'libstdc++-6.dll',
    'libbz2-1.dll',
    'libz-1.dll',
    'liblzma-5.dll',
    'libiconv-2.dll',
    'libva.dll',
    'libva_win32.dll',
    'avutil-61.dll',
    'swresample-7.dll',
    'swscale-10.dll',
    'avcodec-63.dll',
    'avformat-63.dll',
    'avfilter-12.dll',
    'avdevice-63.dll',
    'libffmpegkit.dll',
  ];

  FfmpegControllerDesktop({required this.libDir});

  void _ensureLoaded() {
    if (_initialized) return;

    final DynamicLibrary mainLib;
    if (Platform.isWindows) {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final setDllDir = kernel32.lookupFunction<_SetDllDirectoryWNative,
          _SetDllDirectoryWDart>('SetDllDirectoryW');
      final pathPtr = libDir.toNativeUtf16();
      try {
        setDllDir(pathPtr);
      } finally {
        calloc.free(pathPtr);
      }

      for (final name in _windowsPreloadOrder) {
        final fullPath = p.join(libDir, name);
        if (File(fullPath).existsSync()) {
          _loadedLibs.add(DynamicLibrary.open(fullPath));
        }
      }
      mainLib = _loadedLibs.last;
    } else {
      for (final name in _linuxLoadOrder) {
        final fullPath = p.join(libDir, name);
        if (!File(fullPath).existsSync()) {
          throw StateError('Missing FFmpegKit library: $fullPath');
        }
        _loadedLibs.add(DynamicLibrary.open(fullPath));
      }
      mainLib = _loadedLibs.last;
    }

    _createFfmpegSession = mainLib
        .lookupFunction<_CreateSessionNative, _CreateSessionDart>(
          'ffmpegkit_create_ffmpeg_session',
        );
    _createFfprobeSession = mainLib
        .lookupFunction<_CreateSessionNative, _CreateSessionDart>(
          'ffmpegkit_create_ffprobe_session',
        );
    _createMediaInfoSession = mainLib
        .lookupFunction<_CreateSessionNative, _CreateSessionDart>(
          'ffmpegkit_create_media_information_session',
        );
    _asyncFfmpegExecute = mainLib
        .lookupFunction<_SessionVoidNative, _SessionVoidDart>(
          'ffmpegkit_async_ffmpeg_execute',
        );
    _asyncFfprobeExecute = mainLib
        .lookupFunction<_SessionVoidNative, _SessionVoidDart>(
          'ffmpegkit_async_ffprobe_execute',
        );
    _mediaInfoExecute = mainLib
        .lookupFunction<_SessionTimeoutVoidNative, _SessionTimeoutVoidDart>(
          'ffmpegkit_media_information_execute',
        );
    _sessionGetState =
        mainLib.lookupFunction<_SessionIntNative, _SessionIntDart>(
          'ffmpegkit_session_get_state',
        );
    _sessionGetReturnCode =
        mainLib.lookupFunction<_SessionIntNative, _SessionIntDart>(
          'ffmpegkit_session_get_return_code',
        );
    _sessionGetDuration =
        mainLib.lookupFunction<_SessionLongNative, _SessionLongDart>(
          'ffmpegkit_session_get_duration',
        );
    _sessionGetFailStackTrace =
        mainLib.lookupFunction<_SessionStrNative, _SessionStrDart>(
          'ffmpegkit_session_get_fail_stack_trace',
        );
    _sessionGetAllLogsAsString = mainLib
        .lookupFunction<_SessionTimeoutStrNative, _SessionTimeoutStrDart>(
          'ffmpegkit_session_get_all_logs_as_string',
        );
    _sessionGetStatisticsJson =
        mainLib.lookupFunction<_SessionStrNative, _SessionStrDart>(
          'ffmpegkit_session_get_statistics_json',
        );
    _getMediaInfoJson =
        mainLib.lookupFunction<_SessionStrNative, _SessionStrDart>(
          'ffmpegkit_get_media_information_json',
        );
    _cancelAll =
        mainLib.lookupFunction<_VoidNative, _VoidDart>('ffmpegkit_cancel');
    _cancelSession = mainLib
        .lookupFunction<_SessionVoidNative, _SessionVoidDart>(
          'ffmpegkit_cancel_session',
        );
    _getFfmpegVersion = mainLib.lookupFunction<_StrNative, _StrDart>(
      'ffmpegkit_get_ffmpeg_version',
    );
    _getPackageName = mainLib.lookupFunction<_StrNative, _StrDart>(
      'ffmpegkit_get_package_name',
    );
    _free = mainLib.lookupFunction<_FreeNative, _FreeDart>('ffmpegkit_free');

    _initialized = true;
  }

  String? _takeCString(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _free(ptr.cast<Void>());
    }
  }

  int _createSession(
    _CreateSessionDart creator,
    List<String> arguments,
  ) {
    final argv = calloc<Pointer<Utf8>>(arguments.length);
    final allocated = <Pointer<Utf8>>[];
    try {
      for (var i = 0; i < arguments.length; i++) {
        final s = arguments[i].toNativeUtf8();
        allocated.add(s);
        argv[i] = s;
      }
      final rawJson = _takeCString(creator(argv, arguments.length));
      if (rawJson == null || rawJson.isEmpty) {
        throw StateError('FFmpegKit failed to create session.');
      }
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      final sessionId = (decoded['sessionId'] as num?)?.toInt();
      if (sessionId == null || sessionId <= 0) {
        throw StateError('FFmpegKit returned invalid sessionId: $rawJson');
      }
      return sessionId;
    } finally {
      for (final ptr in allocated) {
        calloc.free(ptr);
      }
      calloc.free(argv);
    }
  }

  Future<FfmpegResult> _runAsyncAndPoll(
    int sessionId, {
    required bool isProbe,
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  }) async {
    onSessionStarted?.call(sessionId);
    if (isProbe) {
      _asyncFfprobeExecute(sessionId);
    } else {
      _asyncFfmpegExecute(sessionId);
    }

    int lastStatsCount = 0;
    while (true) {
      final state = _sessionGetState(sessionId);
      if (onStatistics != null && !isProbe) {
        final statsRaw = _takeCString(_sessionGetStatisticsJson(sessionId));
        if (statsRaw != null && statsRaw.isNotEmpty) {
          try {
            final list = jsonDecode(statsRaw);
            if (list is List && list.length > lastStatsCount) {
              for (var i = lastStatsCount; i < list.length; i++) {
                final entry = list[i];
                if (entry is Map<String, dynamic>) {
                  onStatistics(FfmpegStatistics.fromJson(entry));
                }
              }
              lastStatsCount = list.length;
            }
          } catch (_) {}
        }
      }
      if (state == _stateCompleted || state == _stateFailed) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }

    final rc = _sessionGetReturnCode(sessionId);
    final durationMs = _sessionGetDuration(sessionId);
    final failTrace = _takeCString(_sessionGetFailStackTrace(sessionId));
    final output =
        _takeCString(_sessionGetAllLogsAsString(sessionId, 2000)) ?? '';
    if (onLog != null && output.isNotEmpty) {
      for (final line in const LineSplitter().convert(output)) {
        onLog(line);
      }
    }

    return FfmpegResult(
      sessionId: sessionId,
      returnCode: FfmpegReturnCode(rc),
      output: output,
      failStackTrace: (failTrace?.isNotEmpty ?? false) ? failTrace : null,
      durationMs: durationMs,
    );
  }

  @override
  Future<FfmpegResult> execute(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  }) async {
    _ensureLoaded();
    final sessionId = _createSession(_createFfmpegSession, arguments);
    return _runAsyncAndPoll(
      sessionId,
      isProbe: false,
      onLog: onLog,
      onStatistics: onStatistics,
      onSessionStarted: onSessionStarted,
    );
  }

  @override
  Future<FfmpegResult> executeFFprobe(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
  }) async {
    _ensureLoaded();
    final sessionId = _createSession(_createFfprobeSession, arguments);
    return _runAsyncAndPoll(sessionId, isProbe: true, onLog: onLog);
  }

  @override
  Future<void> cancel([int? sessionId]) async {
    if (!_initialized) return;
    if (sessionId == null) {
      _cancelAll();
    } else {
      _cancelSession(sessionId);
    }
  }

  @override
  Future<Map<String, dynamic>?> getMediaInformation(
    String path, {
    int timeoutMs = 10000,
  }) async {
    _ensureLoaded();
    final args = <String>[
      '-v',
      'error',
      '-hide_banner',
      '-print_format',
      'json',
      '-show_format',
      '-show_streams',
      '-show_chapters',
      '-i',
      path,
    ];
    final sessionId = _createSession(_createMediaInfoSession, args);
    _mediaInfoExecute(sessionId, timeoutMs);
    final raw = _takeCString(_getMediaInfoJson(sessionId));
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  @override
  Future<String?> getFfmpegVersion() async {
    _ensureLoaded();
    return _takeCString(_getFfmpegVersion());
  }

  @override
  Future<String?> getPackageName() async {
    _ensureLoaded();
    return _takeCString(_getPackageName());
  }
}
