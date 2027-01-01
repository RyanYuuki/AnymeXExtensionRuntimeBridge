import 'dart:convert';
import 'dart:io';

import '../../Settings/KvStore.dart';
import '../Shared/QuickJsBytecodeCache.dart';
import '../Shared/StreamlahJsWorker.dart';
import 'Models/YorinSource.dart';

class YorinRuntime {
  static String _prefsKey(YorinSource source) =>
      'yorin_prefs_${source.pkg ?? source.id ?? 'default'}';

  static Map<String, String> loadPrefs(YorinSource source) {
    final raw = getVal<String>(_prefsKey(source));
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return {};
  }

  static Future<void> savePrefs(
    YorinSource source,
    Map<String, String?> updates,
  ) async {
    if (updates.isEmpty) return;
    final current = loadPrefs(source);
    updates.forEach((k, v) {
      if (v == null) {
        current.remove(k);
      } else {
        current[k] = v;
      }
    });
    await KvStore.set(_prefsKey(source), jsonEncode(current));
  }

  static Future<dynamic> call({
    required YorinSource source,
    required String method,
    List<dynamic> args = const [],
    Duration timeout = const Duration(seconds: 45),
    String? overrideCode,
  }) async {
    final code = overrideCode ??
        (source.scriptPath != null && source.scriptPath!.isNotEmpty
            ? await File(source.scriptPath!).readAsString()
            : '');
    if (code.isEmpty) {
      throw StateError('Yorin extension script missing for ${source.name}');
    }

    final yorinJs = await StreamlahJsWorker.loadAsset('yorin.js');
    final yorinMediaJs =
        source.isMedia ? await StreamlahJsWorker.loadAsset('yorin-media.js') : '';
    final prefs = loadPrefs(source);
    final meta = {
      'kind': source.isMedia ? 'media' : 'manga',
      'index': source.sourceIndex ?? 0,
      if (source.mediaId != null && source.mediaId!.isNotEmpty)
        'id': source.mediaId,
    };

    final setupCode =
        'globalThis.__YORIN__ = ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(meta))};'
        'globalThis.__MYO_STORE__ = ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(prefs))};';

    final wrappedExt =
        '${QuickJsBytecodeCache.escapeNonAscii(code)}\n'
        ';globalThis.__yorin_ext = typeof __extension !== "undefined" ? __extension : null;'
        'if (typeof __mediaExtension !== "undefined") globalThis.__mediaExtension = __mediaExtension;';

    final scripts = <Map<String, String>>[
      {'key': '', 'code': setupCode, 'name': 'yorin-setup.js'},
      {'key': 'yorin.js', 'code': yorinJs, 'name': 'yorin.js'},
      if (source.isMedia && yorinMediaJs.isNotEmpty)
        {'key': 'yorin-media.js', 'code': yorinMediaJs, 'name': 'yorin-media.js'},
      {'key': '', 'code': wrappedExt, 'name': '${source.pkg ?? 'yorin'}.js'},
    ];

    final callJs =
        'globalThis.__myo_call(${jsonEncode(method)}, ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(args))});';

    final result = await StreamlahJsWorker.run(
      label: 'Yorin[${source.name ?? source.pkg}]',
      scripts: scripts,
      callJs: callJs,
      timeout: timeout,
      recordHls: source.isMedia,
    );

    if (result.prefs.isNotEmpty) {
      await savePrefs(source, result.prefs);
    }

    return result.value;
  }
}
