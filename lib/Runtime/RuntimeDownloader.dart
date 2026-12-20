import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:archive/archive_io.dart';
import '../AnymeXBridge.dart';
import '../Engines/JavaEngine/Bridge/EmbeddedJvmBridge.dart';
import 'Bridge/BridgeDispatcher.dart';
import 'RuntimePaths.dart';
import 'RuntimeController.dart';

class BridgeChannelMetadata {
  final String channel;
  final String version;
  final String title;
  final String apkUrl;
  final String jarUrl;

  const BridgeChannelMetadata({
    required this.channel,
    required this.version,
    required this.title,
    required this.apkUrl,
    required this.jarUrl,
  });

  factory BridgeChannelMetadata.fromJson(String channel, Map<String, dynamic> json) {
    final version = (json['version'] as String? ?? json['tag'] as String? ?? '').trim();
    final title = (json['title'] as String? ?? '').trim();
    final rawApkUrl = (json['apkUrl'] as String? ?? '').trim();
    final rawJarUrl = (json['jarUrl'] as String? ?? '').trim();

    final apkUrl = rawApkUrl.isNotEmpty
        ? rawApkUrl
        : (version.isNotEmpty
            ? 'https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge/releases/download/$version/anymex_runtime_host.apk'
            : RuntimeDownloader.androidApkUrl);
    final jarUrl = rawJarUrl.isNotEmpty
        ? rawJarUrl
        : (version.isNotEmpty
            ? 'https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge/releases/download/$version/anymex_desktop_runtime.jar'
            : RuntimeDownloader.desktopJarUrl);

    return BridgeChannelMetadata(
      channel: channel,
      version: version,
      title: title.isNotEmpty ? title : version,
      apkUrl: apkUrl,
      jarUrl: jarUrl,
    );
  }
}

class RuntimeDownloader {
  static final RuntimeDownloader _instance = RuntimeDownloader._internal();
  factory RuntimeDownloader() => _instance;
  RuntimeDownloader._internal();

  final _paths = RuntimePaths();
  final _client = http.Client();

  static const String metadataJsonUrl =
      "https://raw.githubusercontent.com/RyanYuuki/AnymeXExtensionRuntimeBridge/main/metadata.json";
  static const String androidApkUrl =
      "https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge/releases/latest/download/anymex_runtime_host.apk";
  static const String desktopJarUrl =
      "https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge/releases/latest/download/anymex_desktop_runtime.jar";
  static const String dex2jarUrl =
      "https://github.com/pxb1988/dex2jar/releases/download/v2.4/dex-tools-v2.4.zip";

  Future<BridgeChannelMetadata?> fetchChannelMetadata({bool isBeta = false}) async {
    try {
      final response = await _client
          .get(Uri.parse(metadataJsonUrl))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return null;
      final root = Map<String, dynamic>.from(decoded);
      final channelKey = isBeta ? 'beta' : 'stable';
      final rawChannel = root[channelKey] ?? root['stable'];
      if (rawChannel is! Map) return null;

      final metadata = BridgeChannelMetadata.fromJson(
        channelKey,
        Map<String, dynamic>.from(rawChannel),
      );
      if (metadata.version.isEmpty) return null;
      return metadata;
    } catch (_) {
      return null;
    }
  }

  static String get _jreUrl {
    if (Platform.isWindows) {
      return "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12+7/OpenJDK17U-jre_x64_windows_hotspot_17.0.12_7.zip";
    } else if (Platform.isMacOS) {
      final arch = _getMacArch();
      if (arch == 'arm64') {
        return "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12+7/OpenJDK17U-jre_aarch64_mac_hotspot_17.0.12_7.tar.gz";
      } else {
        return "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12+7/OpenJDK17U-jre_x64_mac_hotspot_17.0.12_7.tar.gz";
      }
    } else {
      final arch = _getLinuxArch();
      if (arch == 'aarch64' || arch == 'arm64') {
        return "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12+7/OpenJDK17U-jre_aarch64_linux_hotspot_17.0.12_7.tar.gz";
      } else {
        return "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12+7/OpenJDK17U-jre_x64_linux_hotspot_17.0.12_7.tar.gz";
      }
    }
  }

  static String _getMacArch() {
    try {
      final result = Process.runSync('uname', ['-m']);
      return result.stdout.toString().trim().toLowerCase();
    } catch (_) {
      return 'x64';
    }
  }

  static String _getLinuxArch() {
    try {
      final result = Process.runSync('uname', ['-m']);
      return result.stdout.toString().trim().toLowerCase();
    } catch (_) {
      return 'x64';
    }
  }

  static Future<bool> isValidZip(File file, {int minBytes = 1024 * 1024}) async {
    try {
      if (!await file.exists()) return false;
      final len = await file.length();
      if (len < minBytes) return false;
      final raf = await file.open(mode: FileMode.read);
      try {
        final header = await raf.read(4);
        if (header.length < 4 ||
            header[0] != 0x50 ||
            header[1] != 0x4B ||
            header[2] != 0x03 ||
            header[3] != 0x04) {
          return false;
        }
        final searchLen = len < 65557 ? len : 65557;
        await raf.setPosition(len - searchLen);
        final tail = await raf.read(searchLen);
        var hasEocd = false;
        for (var i = tail.length - 4; i >= 0; i--) {
          if (tail[i] == 0x50 &&
              tail[i + 1] == 0x4B &&
              tail[i + 2] == 0x05 &&
              tail[i + 3] == 0x06) {
            hasEocd = true;
            break;
          }
        }
        return hasEocd;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  static Future<void> applyPendingBridgeUpdate(String bridgePath) async {
    final pendingFile = File('$bridgePath.pending');
    if (!await pendingFile.exists()) return;
    try {
      if (await isValidZip(pendingFile, minBytes: 1024)) {
        await RuntimeDownloader()._replaceTargetFile(pendingFile, bridgePath);
      } else {
        await pendingFile.delete();
      }
    } catch (_) {}
  }

  Future<void> setupRuntime({
    String? customUrl,
    bool force = false,
    String? localApkPath,
    bool isBeta = false,
  }) async {
    final controller = RuntimeController.it;
    if (controller.isDownloading.value) return;

    controller.isDownloading.value = true;
    controller.updateStatus("Initializing setup...");
    controller.updateProgress(0.0, "");

    try {
      final bridgePath = await _paths.bridgePath;
      final bridgeFile = File(bridgePath);
      final jreDir = await _paths.jreDir;
      final toolsDir = await _paths.toolsDir;
      final dex2jarPath = await _paths.dex2jarPath;

      final bool isDesktop = !Platform.isAndroid && !Platform.isIOS;
      final bool wasBridgeRunning = isDesktop && BridgeDispatcher().isInitialized;

      if (Platform.isIOS && force) {
        await EmbeddedJvmBridge.clearCrashFlag();
      }

      var isBridgeInvalid = false;
      if (localApkPath == null && await bridgeFile.exists()) {
        final isValid = await isValidZip(bridgeFile, minBytes: Platform.isAndroid ? 5 * 1024 * 1024 : 1024);
        if (!isValid) {
          isBridgeInvalid = true;
          try {
            if (isDesktop && BridgeDispatcher().isInitialized) {
              await BridgeDispatcher().disposeAsync();
            }
            await bridgeFile.delete();
          } catch (_) {
            if (Platform.isWindows) {
              await _releaseWindowsJarLocks(bridgeFile.path);
              try {
                await bridgeFile.delete();
              } catch (_) {}
            }
          }
        }
      }

      if (isDesktop && !force && !isBridgeInvalid) {
        await applyPendingBridgeUpdate(bridgeFile.path);
      }

      bool needsBridge =
          (localApkPath == null) && (force || isBridgeInvalid || !await bridgeFile.exists());
      bool needsJre = isDesktop && !await jreDir.exists();
      bool needsDex2jar = isDesktop && !File(dex2jarPath).existsSync();

      int totalFiles =
          (needsBridge ? 1 : 0) + (needsJre ? 1 : 0) + (needsDex2jar ? 1 : 0);
      int currentFileIndex = 0;

      BridgeChannelMetadata? channelMetadata;
      if (needsBridge) {
        currentFileIndex++;
        if (customUrl == null) {
          channelMetadata = await fetchChannelMetadata(isBeta: isBeta);
        }
        final downloadUrl = customUrl ??
            (Platform.isAndroid
                ? (channelMetadata?.apkUrl ?? androidApkUrl)
                : (channelMetadata?.jarUrl ?? desktopJarUrl));
        final label = Platform.isAndroid ? "Runtime APK" : "Bridge JAR";
        final stepPrefix = totalFiles > 1 ? "($currentFileIndex/$totalFiles) " : "";
        await _downloadFile(downloadUrl, bridgeFile.path, "$stepPrefix$label");
      }

      if (needsJre) {
        currentFileIndex++;
        final ext = Platform.isWindows ? ".zip" : ".tar.gz";
        final jreArchive = File(p.join((await _paths.runtimeDir).path, "jre_archive$ext"));

        final stepPrefix = totalFiles > 1 ? "($currentFileIndex/$totalFiles) " : "";
        await _downloadFile(_jreUrl, jreArchive.path, "${stepPrefix}Java Runtime");

        controller.updateStatus("Extracting Java Runtime...");
        await _extractArchive(jreArchive.path, jreDir.path);

        if (await jreArchive.exists()) await jreArchive.delete();

        if (Platform.isMacOS) {
          controller.updateStatus("Applying macOS permissions...");
          await Process.run('xattr', ['-cr', jreDir.path]);
          final jreBinDir = Directory(p.join(jreDir.path, 'Contents', 'Home', 'bin'));
          if (await jreBinDir.exists()) {
            await Process.run('chmod', ['-R', '+x', jreBinDir.path]);
          } else {
            final altBinDir = Directory(p.join(jreDir.path, 'bin'));
            if (await altBinDir.exists()) {
              await Process.run('chmod', ['-R', '+x', altBinDir.path]);
            }
          }
        } else if (Platform.isLinux) {
          controller.updateStatus("Applying Linux permissions...");
          final binDir = Directory(p.join(jreDir.path, 'bin'));
          if (await binDir.exists()) {
            await Process.run('chmod', ['-R', '+x', binDir.path]);
          }
          final libDir = Directory(p.join(jreDir.path, 'lib'));
          if (await libDir.exists()) {
            await Process.run('chmod', ['-R', 'a+r', libDir.path]);
          }
        }
      }

      if (needsDex2jar) {
        currentFileIndex++;
        final stepPrefix = totalFiles > 1 ? "($currentFileIndex/$totalFiles) " : "";
        final zipPath = p.join(toolsDir.path, 'dex2jar.zip');
        await _downloadFile(dex2jarUrl, zipPath, "${stepPrefix}Dex2Jar");

        controller.updateStatus("Extracting Dex2Jar...");
        await _extractArchive(zipPath, toolsDir.path);
        if (File(zipPath).existsSync()) File(zipPath).deleteSync();

        if (Platform.isLinux || Platform.isMacOS) {
          controller.updateStatus("Applying Dex2Jar permissions...");
          await Process.run('chmod', ['+x', dex2jarPath]);
          final dexBinDir = Directory(p.dirname(dex2jarPath));
          if (await dexBinDir.exists()) {
            await for (final file in dexBinDir.list()) {
              if (file is File && file.path.endsWith('.sh')) {
                await Process.run('chmod', ['+x', file.path]);
              }
            }
          }
        }
      }

      controller.updateStatus("Finalizing bridge...");
      bool isLoaded;

      if (Platform.isAndroid) {
        var hostApkPath = bridgeFile.path;
        if (localApkPath != null) {
          if (localApkPath != bridgeFile.path) {
            if (!await bridgeFile.parent.exists()) {
              await bridgeFile.parent.create(recursive: true);
            }
            await File(localApkPath).copy(bridgeFile.path);
          }
          hostApkPath = bridgeFile.path;
        }
        isLoaded = await AnymeXRuntimeBridge.loadAnymeXRuntimeHost(hostApkPath);
      } else {
        if (wasBridgeRunning &&
            await bridgeFile.exists() &&
            !await File('${bridgeFile.path}.pending').exists()) {
          await BridgeDispatcher().initialize(bridgeFile.path);
        }
        isLoaded = true;
      }

      if (isLoaded) {
        if (channelMetadata != null && channelMetadata.version.isNotEmpty) {
          AnymeXRuntimeBridge.setInstalledRelease(
            channelMetadata.version,
            channelMetadata.title,
          );
        }
        controller.updateStatus("Ready.");
        controller.setReady(true);
      } else {
        if (localApkPath == null && await bridgeFile.exists()) {
          try {
            await bridgeFile.delete();
          } catch (_) {}
        }
        throw Exception("Failed to load runtime bridge host.");
      }
    } catch (e) {
      if (e.toString().contains("404")) {
        controller.setError("Runtime not found! The release might not be published yet.");
      } else {
        controller.setError(e.toString());
      }
    } finally {
      controller.isDownloading.value = false;
    }
  }

  Future<void> _downloadFile(String url, String savePath, String label) async {
    final controller = RuntimeController.it;
    controller.updateStatus("Downloading $label...");

    final request = http.Request('GET', Uri.parse(url));
    final response = await _client.send(request);
    
    if (response.statusCode != 200) {
      throw Exception("Failed to download $label: HTTP ${response.statusCode}");
    }

    final totalSize = response.contentLength ?? 0;
    var downloaded = 0;
    var tempPath = "$savePath.tmp";
    var tempFile = File(tempPath);
    if (await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {
        tempPath = "$savePath.${DateTime.now().microsecondsSinceEpoch}.tmp";
        tempFile = File(tempPath);
      }
    }
    final sink = tempFile.openWrite();

    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        downloaded += chunk.length;
        
        if (totalSize > 0) {
          final progress = (downloaded / totalSize).clamp(0.0, 1.0);
          final info = "${(downloaded / 1024 / 1024).toStringAsFixed(1)} MB / ${(totalSize / 1024 / 1024).toStringAsFixed(1)} MB";
          controller.updateProgress(progress, info);
        } else {
          controller.updateProgress(0.0, "${(downloaded / 1024 / 1024).toStringAsFixed(1)} MB downloaded");
        }
      }
      await sink.flush();
      await sink.close();

      if (totalSize > 0 && downloaded < totalSize) {
        throw Exception("Download incomplete: received $downloaded bytes of expected $totalSize bytes");
      }

      if (savePath.endsWith('.apk') || savePath.endsWith('.jar') || savePath.endsWith('.zip')) {
        final isValid = await isValidZip(tempFile, minBytes: savePath.endsWith('.apk') ? 5 * 1024 * 1024 : 1024);
        if (!isValid) {
          throw Exception("Downloaded file is invalid or corrupted");
        }
      }

      await _replaceTargetFile(tempFile, savePath);
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _releaseWindowsJarLocks(String jarPath) async {
    if (!Platform.isWindows) return;
    try {
      final toolsDir = p.dirname(jarPath);
      final jarName = p.basename(jarPath);
      await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r"$dir = $env:ANYMEX_LOCK_DIR; $name = $env:ANYMEX_LOCK_NAME; "
              r"Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | "
              r"Where-Object { $_.Name -ieq 'java.exe' -and $_.CommandLine -and $_.CommandLine.IndexOf($dir, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -and ($_.CommandLine.IndexOf($name, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or $_.CommandLine.IndexOf('.runtime_cache', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) } | "
              r"ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }",
        ],
        environment: {
          'ANYMEX_LOCK_DIR': toolsDir,
          'ANYMEX_LOCK_NAME': jarName,
        },
      ).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<void> _replaceTargetFile(File tempFile, String savePath) async {
    final isDesktopJar = !Platform.isAndroid && !Platform.isIOS && savePath.endsWith('.jar');
    if (isDesktopJar && BridgeDispatcher().isInitialized) {
      await BridgeDispatcher().disposeAsync();
    }

    FileSystemException? lastError;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) {
        await Future.delayed(Duration(milliseconds: 150 * attempt));
      }
      try {
        final targetFile = File(savePath);
        if (await targetFile.exists()) {
          await targetFile.delete();
        }
        await tempFile.rename(savePath);
        return;
      } on FileSystemException catch (e) {
        lastError = e;
        if (attempt == 0 && Platform.isWindows && isDesktopJar) {
          await _releaseWindowsJarLocks(savePath);
        }
      }
    }

    if (Platform.isWindows && isDesktopJar) {
      final pendingFile = File('$savePath.pending');
      if (await pendingFile.exists()) {
        try {
          await pendingFile.delete();
        } catch (_) {}
      }
      await tempFile.rename(pendingFile.path);
      return;
    }

    throw lastError!;
  }

  Future<void> _extractArchive(String archivePath, String targetDir) async {
    final targetDirObj = Directory(targetDir);
    if (!await targetDirObj.exists()) await targetDirObj.create(recursive: true);

    try {
      if (archivePath.endsWith('.zip')) {
        final bytes = await File(archivePath).readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes);
        for (final file in archive) {
          final filename = file.name;
          if (file.isFile) {
            final data = file.content as List<int>;
            File(p.join(targetDir, filename))
              ..createSync(recursive: true)
              ..writeAsBytesSync(data);
          } else {
            Directory(p.join(targetDir, filename)).createSync(recursive: true);
          }
        }
      } else if (archivePath.endsWith('.tar.gz')) {
        final bytes = await File(archivePath).readAsBytes();
        final gzipBytes = GZipDecoder().decodeBytes(bytes);
        final archive = TarDecoder().decodeBytes(gzipBytes);
        for (final file in archive) {
          final filename = file.name;
          if (file.isFile) {
            final data = file.content as List<int>;
            File(p.join(targetDir, filename))
              ..createSync(recursive: true)
              ..writeAsBytesSync(data);
          } else {
            Directory(p.join(targetDir, filename)).createSync(recursive: true);
          }
        }
      } else {
        throw Exception("Unsupported archive format: $archivePath");
      }
    } catch (e) {
      throw Exception("Extraction failed: $e");
    }
    await _flattenJreFolder(targetDir);
  }

  Future<void> _flattenJreFolder(String jrePath) async {
    final dir = Directory(jrePath);
    final entities = await dir.list().toList();
    if (entities.length == 1 && entities.first is Directory) {
      final innerDir = entities.first as Directory;
      for (final entity in await innerDir.list().toList()) {
        final newPath = p.join(jrePath, p.basename(entity.path));
        await entity.rename(newPath);
      }
      await innerDir.delete();
    }
  }
}
