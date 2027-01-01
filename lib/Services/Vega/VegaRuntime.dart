import 'dart:convert';
import 'dart:io';

import '../../Settings/KvStore.dart';
import '../Shared/QuickJsBytecodeCache.dart';
import '../Shared/StreamlahJsWorker.dart';
import 'Models/VegaSource.dart';

class VegaRuntime {
  static final Map<String, Map<String, dynamic>> _stateCache = {};
  static const int _maxStateChars = 64000;

  static String _prefsKey(VegaSource source) =>
      'vega_prefs_${source.value ?? source.id ?? 'default'}';

  static Map<String, String> loadPrefs(VegaSource source) {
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
    VegaSource source,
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

  static List<String> _neededModules(String method) {
    switch (method) {
      case 'about':
        return ['catalog', 'posts', 'settings'];
      case 'catalog':
        return ['catalog'];
      case 'posts':
      case 'search':
        return ['posts'];
      case 'meta':
        return ['meta'];
      case 'episodes':
        return ['episodes'];
      case 'stream':
        return ['stream'];
      case 'settings':
      case 'setting':
        return ['settings'];
      default:
        return ['posts', 'meta', 'stream', 'catalog', 'episodes', 'settings'];
    }
  }

  static String _wrapModule(String name, String code) {
    final safe = QuickJsBytecodeCache.escapeNonAscii(code);
    return 'globalThis.__vega_mod = globalThis.__vega_mod || {};'
        'globalThis.__vega_mod[${jsonEncode(name)}] = (function () {'
        'var module = { exports: {} };'
        '(function (exports, module, require) {"use strict";\n$safe\n})'
        '.call(undefined, module.exports, module, function () { return {}; });'
        'return module.exports;'
        '})();';
  }

  static Future<Map<String, String>> tidy(Map<String, String> modules) async {
    final tidyJs = await StreamlahJsWorker.loadAsset('vega-tidy.js');
    if (tidyJs.isEmpty) return modules;
    try {
      final res = await StreamlahJsWorker.run(
        label: 'VegaTidy',
        scripts: [
          {'key': 'vega-tidy.js', 'code': tidyJs, 'name': 'vega-tidy.js'},
        ],
        callJs:
            'globalThis.__vega_tidy(${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(modules))});',
        timeout: const Duration(seconds: 60),
      );
      if (res.value is Map) {
        return (res.value as Map).map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        );
      }
    } catch (_) {}
    return modules;
  }

  static Future<dynamic> call({
    required VegaSource source,
    required String method,
    List<dynamic> args = const [],
    Duration timeout = const Duration(seconds: 45),
    Map<String, String>? overrideModules,
  }) async {
    Map<String, String> modules;
    if (overrideModules != null) {
      modules = overrideModules;
    } else {
      final path = source.bundlePath;
      if (path == null || path.isEmpty) {
        throw StateError('Vega bundle missing for ${source.name}');
      }
      final raw = await File(path).readAsString();
      final decoded = jsonDecode(raw) as Map;
      modules = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    }

    final name = source.value ?? source.id ?? 'vega';
    final vegaJs = await StreamlahJsWorker.loadAsset('vega.js');
    final prefs = loadPrefs(source);
    final state = _stateCache[name] ?? const <String, dynamic>{};

    final setupCode =
        'globalThis.__VEGA_NAME__ = ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(name))};'
        'globalThis.__VEGA_STORE__ = ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(prefs))};'
        'globalThis.__VEGA_STATE__ = ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(state))};';

    final needed = _neededModules(method);
    final modCodeBuf = StringBuffer();
    for (final modName in needed) {
      final modSource = modules[modName];
      if (modSource == null || modSource.isEmpty) {
        if (modName == 'episodes' && method == 'episodes') {
          throw StateError('Vega provider $name has no episodes module');
        }
        continue;
      }
      modCodeBuf.writeln(_wrapModule(modName, modSource));
    }

    final scripts = <Map<String, String>>[
      {'key': '', 'code': setupCode, 'name': 'vega-setup.js'},
      {'key': 'vega.js', 'code': vegaJs, 'name': 'vega.js'},
      {'key': '', 'code': modCodeBuf.toString(), 'name': 'vega-$name.js'},
    ];

    final callJs =
        'globalThis.__vega_call(${jsonEncode(method)}, ${QuickJsBytecodeCache.escapeNonAscii(jsonEncode(args))});';

    final result = await StreamlahJsWorker.run(
      label: 'Vega[${source.name ?? name}]',
      scripts: scripts,
      callJs: callJs,
      timeout: timeout,
      recordHls: method == 'stream',
    );

    if (result.prefs.isNotEmpty) {
      await savePrefs(source, result.prefs);
    }
    if (result.state != null) {
      final encoded = jsonEncode(result.state);
      if (encoded.length <= _maxStateChars) {
        _stateCache[name] = result.state!;
      }
    }

    return result.value;
  }
}
