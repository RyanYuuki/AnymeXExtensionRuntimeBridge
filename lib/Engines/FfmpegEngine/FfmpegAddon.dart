import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../ExtensionBridge.dart';
import '../../Extensions/Addon.dart';
import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import 'FfmpegController.dart';
import 'FfmpegControllerAndroid.dart';
import 'FfmpegControllerDarwin.dart';
import 'FfmpegControllerDesktop.dart';
import 'Models/FfmpegModels.dart';

class _FfmpegAssetSpec {
  final String version;
  final String url;
  final String sha256;
  final String archiveFileName;
  final String subDir;

  const _FfmpegAssetSpec({
    required this.version,
    required this.url,
    required this.sha256,
    required this.archiveFileName,
    required this.subDir,
  });
}

class FfmpegAddon extends Addon {
  http.Client get _client => AnymeXExtensionBridge.context.http ?? http.Client();

  static const String desktopReleaseTag = '9.1.1-min';
  static const String androidAarVersion = '3.0.1';

  static const _linuxX64Asset = _FfmpegAssetSpec(
    version: desktopReleaseTag,
    url:
        'https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/$desktopReleaseTag/ffmpeg-kit-linux-x86_64-min-9.1.1.tar.gz',
    sha256: 'cb52cd869e8200c5358121c747ea7c1e0ccea72ab62e745d1288683e27a567c0',
    archiveFileName: 'ffmpeg-kit-linux-x86_64-min-9.1.1.tar.gz',
    subDir: 'lib',
  );

  static const _windowsX64Asset = _FfmpegAssetSpec(
    version: desktopReleaseTag,
    url:
        'https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/$desktopReleaseTag/ffmpeg-kit-windows-x86_64-min-9.1.1.zip',
    sha256: '4ff799cb07cbe5f63c526025fe5c619f47821635e3a98b27321c9a70cc106133',
    archiveFileName: 'ffmpeg-kit-windows-x86_64-min-9.1.1.zip',
    subDir: 'bin',
  );

  static const _macosAsset = _FfmpegAssetSpec(
    version: desktopReleaseTag,
    url:
        'https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/$desktopReleaseTag/ffmpeg-kit-macos-min-9.1.1.zip',
    sha256: '36ffa2f95b7c1b4e316bb4ec6f66b19a97b91ea82bad8ce58564f05e2a5fa443',
    archiveFileName: 'ffmpeg-kit-macos-min-9.1.1.zip',
    subDir: 'frameworks',
  );

  static const _androidAarAsset = _FfmpegAssetSpec(
    version: androidAarVersion,
    url:
        'https://repo1.maven.org/maven2/com/antonkarpenko/ffmpeg-kit-min/$androidAarVersion/ffmpeg-kit-min-$androidAarVersion.aar',
    sha256: '46415dd0cf2301b369f152cb0ebb741d0a2bcb7775d2d85e64c31238653474a3',
    archiveFileName: 'ffmpeg-kit-min-$androidAarVersion.aar',
    subDir: 'lib',
  );

  FfmpegController? _controller;

  FfmpegAddon();

  @override
  String get id => 'ffmpegkit';

  @override
  String get name => 'FFmpeg (min)';

  @override
  IconData get icon => Icons.movie_filter_rounded;

  String get _versionKey => '${id}_version';
  String get _updateKey => '${id}_update';

  String get version => _currentAsset?.version ?? desktopReleaseTag;

  static bool get isSupported {
    if (Platform.isIOS || Platform.isMacOS) return true;
    if (Platform.isLinux) return Abi.current() == Abi.linuxX64;
    if (Platform.isWindows) return Abi.current() == Abi.windowsX64;
    if (Platform.isAndroid) {
      final abi = Abi.current();
      return abi == Abi.androidArm64 ||
          abi == Abi.androidArm ||
          abi == Abi.androidX64;
    }
    return false;
  }

  static String? get androidAbiDirName {
    switch (Abi.current()) {
      case Abi.androidArm64:
        return 'arm64-v8a';
      case Abi.androidArm:
        return 'armeabi-v7a';
      case Abi.androidX64:
        return 'x86_64';
      default:
        return null;
    }
  }

  _FfmpegAssetSpec? get _currentAsset {
    if (Platform.isLinux && Abi.current() == Abi.linuxX64) {
      return _linuxX64Asset;
    }
    if (Platform.isWindows && Abi.current() == Abi.windowsX64) {
      return _windowsX64Asset;
    }
    if (Platform.isMacOS) return _macosAsset;
    if (Platform.isAndroid && androidAbiDirName != null) {
      return _androidAarAsset;
    }
    return null;
  }

  Future<Directory> get _directory async {
    final dir = await AnymeXExtensionBridge.context.getDirectory(
      subPath: 'bridge/ffmpegkit',
      useSystemPath: true,
      useCustomPath: false,
    );
    if (dir == null) {
      throw Exception('Failed to get FFmpegKit addon directory');
    }
    await dir.create(recursive: true);
    return dir;
  }

  Future<String?> get libraryDir async {
    if (Platform.isIOS) return null;
    final spec = _currentAsset;
    if (spec == null) return null;
    final dir = Directory(p.join((await _directory).path, spec.subDir));
    return await dir.exists() ? dir.path : null;
  }

  Future<File> get _markerFile async {
    final spec = _currentAsset;
    final base = (await _directory).path;
    if (spec == null) return File(p.join(base, 'missing'));
    if (Platform.isLinux) {
      return File(p.join(base, spec.subDir, 'libffmpegkit.so.5'));
    }
    if (Platform.isWindows) {
      return File(p.join(base, spec.subDir, 'libffmpegkit.dll'));
    }
    if (Platform.isAndroid) {
      final isArmv7 = Abi.current() == Abi.androidArm;
      final libName =
          isArmv7 ? 'libffmpegkit_armv7a_neon.so' : 'libffmpegkit.so';
      return File(p.join(base, spec.subDir, libName));
    }
    if (Platform.isMacOS) {
      return File(
        p.join(
          base,
          spec.subDir,
          'ffmpegkit.framework',
          'Versions',
          'A',
          'ffmpegkit',
        ),
      );
    }
    return File(p.join(base, 'missing'));
  }

  @override
  Future<bool> isInstalled() async {
    if (Platform.isIOS) return true;
    if (!isSupported) return false;
    return (await _markerFile).exists();
  }

  Future<FfmpegController> ensureController() async {
    if (!isSupported) {
      throw UnsupportedError(
        'FFmpegKit addon is not available for ${Platform.operatingSystem} (${Abi.current()})',
      );
    }
    if (_controller != null) return _controller!;
    if (Platform.isIOS) {
      return _controller = FfmpegControllerDarwin(frameworksDir: null);
    }
    final dir = await libraryDir;
    if (dir == null || !await isInstalled()) {
      throw StateError('FFmpegKit addon is not installed.');
    }
    if (Platform.isMacOS) {
      return _controller = FfmpegControllerDarwin(frameworksDir: dir);
    }
    if (Platform.isAndroid) {
      return _controller = FfmpegControllerAndroid(libDir: dir);
    }
    return _controller = FfmpegControllerDesktop(libDir: dir);
  }

  Future<FfmpegResult> execute(
    List<String> arguments, {
    FfmpegLogCallback? onLog,
    FfmpegStatisticsCallback? onStatistics,
    FfmpegSessionStartedCallback? onSessionStarted,
  }) async {
    final ctrl = await ensureController();
    return ctrl.execute(
      arguments,
      onLog: onLog,
      onStatistics: onStatistics,
      onSessionStarted: onSessionStarted,
    );
  }

  Future<void> cancel([int? sessionId]) async {
    final ctrl = _controller;
    if (ctrl == null) return;
    await ctrl.cancel(sessionId);
  }

  Future<Map<String, dynamic>?> getMediaInformation(
    String path, {
    int timeoutMs = 10000,
  }) async {
    final ctrl = await ensureController();
    return ctrl.getMediaInformation(path, timeoutMs: timeoutMs);
  }

  @override
  Future<void> install() async {
    if (Platform.isIOS) {
      installed.value = true;
      return;
    }
    if (!isSupported) {
      throw UnsupportedError(
        'FFmpegKit addon is not available for ${Platform.operatingSystem} (${Abi.current()})',
      );
    }
    if (downloading.value) return;

    downloading.value = true;
    progress.value = 0;

    final spec = _currentAsset!;
    final baseDir = await _directory;
    final archiveFile = File(p.join(baseDir.path, spec.archiveFileName));

    try {
      await _downloadAndVerify(spec, archiveFile);
      await _extractArchive(spec, archiveFile, baseDir);

      installed.value = true;
      hasUpdate.value = false;
      setVal(_versionKey, spec.version);
      setVal(_updateKey, false);
      progress.value = 1;

      Logger.log('Installed FFmpegKit (${spec.version})', show: true);
    } finally {
      try {
        if (await archiveFile.exists()) await archiveFile.delete();
      } catch (_) {}
      downloading.value = false;
    }
  }

  @override
  Future<void> uninstall() async {
    await _controller?.cancel();
    _controller = null;

    if (Platform.isIOS) return;

    final dir = await _directory;
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }

    installed.value = false;
    hasUpdate.value = false;
    setVal(_versionKey, '');
    setVal(_updateKey, false);
  }

  @override
  Future<bool> checkForUpdate() async {
    if (!await isInstalled()) return false;
    if (Platform.isIOS) return false;
    final spec = _currentAsset;
    if (spec == null) return false;

    final local = getVal<String>(_versionKey, defaultValue: '') ?? '';
    final update = spec.version != local;
    setVal(_updateKey, update);
    hasUpdate.value = update;
    return update;
  }

  @override
  Future<void> update() async {
    if (!await checkForUpdate()) return;
    await uninstall();
    await install();
  }

  Future<void> _downloadAndVerify(_FfmpegAssetSpec spec, File outFile) async {
    final request = http.Request('GET', Uri.parse(spec.url));
    final response = await _client.send(request);
    if (response.statusCode != 200) {
      throw Exception(
        'Failed to download FFmpegKit (${response.statusCode}): ${spec.url}',
      );
    }

    final sink = outFile.openWrite();
    int received = 0;
    final total = response.contentLength ?? 0;

    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          progress.value = (received / total) * 0.85;
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    final digest = await sha256.bind(outFile.openRead()).first;
    final actual = digest.toString().toLowerCase();
    if (actual != spec.sha256.toLowerCase()) {
      throw Exception(
        'FFmpegKit SHA-256 mismatch: expected ${spec.sha256}, got $actual',
      );
    }
    progress.value = 0.9;
  }

  Future<void> _extractArchive(
    _FfmpegAssetSpec spec,
    File archiveFile,
    Directory baseDir,
  ) async {
    final targetDir = Directory(p.join(baseDir.path, spec.subDir));
    if (await targetDir.exists()) {
      await targetDir.delete(recursive: true);
    }
    await targetDir.create(recursive: true);

    if (Platform.isLinux) {
      final tempExtract = Directory(p.join(baseDir.path, '_extract_tmp'));
      if (await tempExtract.exists()) {
        await tempExtract.delete(recursive: true);
      }
      await tempExtract.create(recursive: true);
      try {
        final res = await Process.run('tar', [
          '-xzf',
          archiveFile.path,
          '-C',
          tempExtract.path,
        ]);
        if (res.exitCode != 0) {
          throw Exception('Failed to extract FFmpegKit tarball: ${res.stderr}');
        }
        final libSrc = Directory(
          p.join(tempExtract.path, 'ffmpeg-kit', 'lib'),
        );
        if (!await libSrc.exists()) {
          throw Exception('Missing ffmpeg-kit/lib inside extracted tarball');
        }
        await targetDir.delete();
        await libSrc.rename(targetDir.path);
      } finally {
        if (await tempExtract.exists()) {
          await tempExtract.delete(recursive: true);
        }
      }
      return;
    }

    if (Platform.isMacOS) {
      final res = await Process.run('/usr/bin/unzip', [
        '-q',
        '-o',
        archiveFile.path,
        '-d',
        targetDir.path,
      ]);
      if (res.exitCode != 0) {
        throw Exception('Failed to extract FFmpegKit macOS zip: ${res.stderr}');
      }
      return;
    }

    final bytes = await archiveFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    if (Platform.isWindows) {
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final normalized = entry.name.replaceAll('\\', '/');
        if (!normalized.startsWith('bin/')) continue;
        if (!normalized.toLowerCase().endsWith('.dll')) continue;
        final fileName = p.basename(normalized);
        final outFile = File(p.join(targetDir.path, fileName));
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
      }
      return;
    }

    if (Platform.isAndroid) {
      final abiName = androidAbiDirName!;
      final prefix = 'jni/$abiName/';
      int extractedCount = 0;
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final normalized = entry.name.replaceAll('\\', '/');
        if (!normalized.startsWith(prefix)) continue;
        if (!normalized.endsWith('.so')) continue;
        final fileName = p.basename(normalized);
        final outFile = File(p.join(targetDir.path, fileName));
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
        await Process.run('chmod', ['444', outFile.path]);
        extractedCount++;
      }
      if (extractedCount == 0) {
        throw Exception('No native libraries found for ABI $abiName in AAR');
      }
      return;
    }
  }
}
