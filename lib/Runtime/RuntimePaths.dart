import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../anymex_extension_runtime_bridge.dart';

class RuntimePaths {
  static final RuntimePaths _instance = RuntimePaths._internal();
  factory RuntimePaths() => _instance;
  RuntimePaths._internal();

  Future<Directory> get runtimeDir async {
    final isDocsBased = Platform.isWindows || Platform.isAndroid || Platform.isLinux || Platform.isMacOS;
    final baseDir = isDocsBased
        ? await getApplicationDocumentsDirectory()
        : await getApplicationSupportDirectory();

    final dir = Directory(
        p.join(baseDir.path, p.basename(AnymeXExtensionBridge.projectName)));

    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> get toolsDir async {
    final root = await runtimeDir;
    final dir = Directory(p.join(root.path, 'Runtime'));

    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> get extensionsDir async {
    final root = await runtimeDir;
    final dir = Directory(p.join(root.path, 'Extensions'));

    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> get bridgePath async {
    final dir = await toolsDir;
    final fileName = Platform.isAndroid
        ? 'anymex_runtime_host.apk'
        : 'anymex_desktop_runtime.jar';
    return p.join(dir.path, fileName);
  }

  Future<Directory> get jreDir async {
    final dir = await toolsDir;
    return Directory(p.join(dir.path, 'jre'));
  }

  Future<String> get dex2jarPath async {
    final dir = await toolsDir;
    final ext = Platform.isWindows ? 'bat' : 'sh';
    return p.join(dir.path, 'dex-tools-v2.4', 'd2j-dex2jar.$ext');
  }

  Future<String?> get javaExecutablePath async {
    if (Platform.isAndroid || Platform.isIOS) return null;

    final jreRoot = await jreDir;
    if (!await jreRoot.exists()) return null;

    final exeName = Platform.isWindows ? 'java.exe' : 'java';
    final path = p.join(jreRoot.path, 'bin', exeName);

    if (await File(path).exists()) {
      return path;
    }

    if (Platform.isMacOS) {
      final macPath = p.join(jreRoot.path, 'Contents', 'Home', 'bin', 'java');
      if (await File(macPath).exists()) {
        return macPath;
      }
      return _findFileRecursive(jreRoot, 'java');
    }

    final linuxFound = await _findFileRecursive(jreRoot, 'java');
    if (linuxFound != null) return linuxFound;

    return _findSystemJava();
  }

  Future<String?> _findSystemJava() async {
    try {
      final cmd = Platform.isWindows ? 'where' : 'which';
      final result = await Process.run(cmd, ['java']);
      if (result.exitCode == 0) {
        final lines = result.stdout
            .toString()
            .split(RegExp(r'\r?\n'))
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty);
        for (final line in lines) {
          if (await File(line).exists()) return line;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _findFileRecursive(Directory dir, String fileName) async {
    try {
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File && p.basename(entity.path) == fileName) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

}
