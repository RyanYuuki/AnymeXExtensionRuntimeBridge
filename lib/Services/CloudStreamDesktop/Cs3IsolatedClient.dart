import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../Runtime/Bridge/BridgeDispatcher.dart';
import '../../Runtime/RuntimePaths.dart';
import '../../Settings/KvStore.dart';
import '../CloudStream/Models/CloudStreamSource.dart';

class Cs3IsolatedClient {
  static int _nextId = 1;
  static final Map<String, String> _providerToCs3 = {};
  static final List<void Function(Map<String, dynamic>)> _eventListeners = [];
  static Timer? _eventPump;
  static bool _pumping = false;

  static void registerProviderPlugin(String providerName, String cs3Path) {
    if (providerName.isNotEmpty && cs3Path.isNotEmpty) {
      _providerToCs3[providerName] = cs3Path;
    }
  }

  static void unregisterPluginPath(String cs3Path) {
    _providerToCs3.removeWhere((_, path) => path == cs3Path);
  }

  static String? pluginPathForProvider(String? providerName) {
    if (providerName == null || providerName.isEmpty) return null;
    return _providerToCs3[providerName];
  }

  static void addEventListener(void Function(Map<String, dynamic>) listener) {
    _eventListeners.add(listener);
    _eventPump ??= Timer.periodic(
      const Duration(milliseconds: 120),
      (_) => _drainEvents(),
    );
  }

  static void removeEventListener(
    void Function(Map<String, dynamic>) listener,
  ) {
    _eventListeners.remove(listener);
    if (_eventListeners.isEmpty) {
      _eventPump?.cancel();
      _eventPump = null;
    }
  }

  static Future<void> _drainEvents() async {
    if (_pumping || _eventListeners.isEmpty) return;
    _pumping = true;
    try {
      final events = await pollEvents();
      if (events.isEmpty) return;
      final snapshot = List.of(_eventListeners);
      for (final ev in events) {
        for (final listener in snapshot) {
          try {
            listener(ev);
          } catch (_) {}
        }
      }
    } catch (_) {
    } finally {
      _pumping = false;
    }
  }

  static Future<String?> resolveCs3Path(CloudStreamSource source) async {
    final byProvider = pluginPathForProvider(source.name) ??
        pluginPathForProvider(source.id);
    if (byProvider != null && await File(byProvider).exists()) {
      return byProvider;
    }

    final candidates = <String>[
      if (source.internalName != null && source.internalName!.isNotEmpty)
        source.internalName!,
      if (source.name != null && source.name!.isNotEmpty) source.name!,
    ];
    for (final raw in candidates) {
      final norm = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      for (final key in ['desktop_cs_meta_$norm', 'desktop_cs_meta_$raw']) {
        final metaStr = getVal<String>(key);
        if (metaStr == null || metaStr.isEmpty) continue;
        try {
          final decoded = jsonDecode(metaStr);
          if (decoded is Map) {
            final saved = decoded['cs3Path']?.toString() ?? '';
            if (saved.isNotEmpty && await File(saved).exists()) {
              return saved;
            }
          }
        } catch (_) {}
      }
    }
    try {
      final extDir = await RuntimePaths().extensionsDir;
      final csDir = Directory(p.join(extDir.path, 'CloudStream'));
      if (await csDir.exists()) {
        for (final raw in candidates) {
          final direct = File(p.join(csDir.path, '$raw.cs3'));
          if (await direct.exists()) return direct.path;
        }
        final normTargets = candidates
            .map((e) => e.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
            .toSet();
        await for (final entity in csDir.list()) {
          if (entity is! File || !entity.path.toLowerCase().endsWith('.cs3')) {
            continue;
          }
          final stem = p
              .basenameWithoutExtension(entity.path)
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (normTargets.contains(stem)) return entity.path;
          for (final t in normTargets) {
            if (t.startsWith(stem) && stem.length >= 4) return entity.path;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<Map<String, dynamic>> send(
    String method,
    Map<String, dynamic> params, {
    int timeoutSeconds = 120,
  }) async {
    final req = jsonEncode({
      'id': _nextId++,
      'method': method,
      'params': params,
    });
    final raw = await BridgeDispatcher().invokeMethod('cs3Request', {
      'requestJson': req,
      'timeoutSeconds': timeoutSeconds,
    });
    if (raw is String && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return {};
  }

  static dynamic unwrapResult(Map<String, dynamic> response) {
    final error = response['error'];
    if (error != null) {
      if (error is Map) {
        final msg = error['message']?.toString() ?? error.toString();
        throw Exception(msg);
      }
      throw Exception(error.toString());
    }
    return response['result'];
  }

  static Future<Map<String, dynamic>> hello() async {
    final res = unwrapResult(await send('hello', const {}));
    return res is Map ? Map<String, dynamic>.from(res) : {};
  }

  static Future<Map<String, dynamic>> loadPlugin(String pluginPath) async {
    final res = await send('loadPlugin', {'path': pluginPath});
    final result = unwrapResult(res);
    final map = result is Map ? Map<String, dynamic>.from(result) : <String, dynamic>{};
    final providers = map['providers'];
    if (providers is List) {
      for (final item in providers.whereType<Map>()) {
        final name = item['name']?.toString() ?? '';
        if (name.isNotEmpty) {
          registerProviderPlugin(name, pluginPath);
        }
      }
    }
    return map;
  }

  static Future<Map<String, dynamic>> reloadPlugin(String pluginPath) async {
    final res = unwrapResult(await send('reloadPlugin', {'path': pluginPath}));
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    unregisterPluginPath(pluginPath);
    final providers = map['providers'];
    if (providers is List) {
      for (final item in providers.whereType<Map>()) {
        final name = item['name']?.toString() ?? '';
        if (name.isNotEmpty) {
          registerProviderPlugin(name, pluginPath);
        }
      }
    }
    return map;
  }

  static Future<Map<String, dynamic>> unloadPlugin(String pluginPath) async {
    unregisterPluginPath(pluginPath);
    final res = await send('unloadPlugin', {'path': pluginPath});
    final result = unwrapResult(res);
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  static Future<Map<String, dynamic>> mainPage({
    required String provider,
    String? pluginPath,
    int page = 1,
    String? section,
  }) async {
    final res = await send('mainPage', {
      'provider': provider,
      if (pluginPath != null && pluginPath.isNotEmpty) 'plugin': pluginPath,
      'page': page,
      if (section != null && section.isNotEmpty) 'section': section,
    });
    final result = unwrapResult(res);
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  static Future<Map<String, dynamic>> search({
    required String provider,
    String? pluginPath,
    required String query,
    int page = 1,
  }) async {
    final res = await send('search', {
      'provider': provider,
      if (pluginPath != null && pluginPath.isNotEmpty) 'plugin': pluginPath,
      'query': query,
      'page': page,
    });
    final result = unwrapResult(res);
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  static Future<Map<String, dynamic>> load({
    required String provider,
    String? pluginPath,
    required String url,
  }) async {
    final res = await send('load', {
      'provider': provider,
      if (pluginPath != null && pluginPath.isNotEmpty) 'plugin': pluginPath,
      'url': url,
    });
    final result = unwrapResult(res);
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  static Future<Map<String, dynamic>> loadLinks({
    required String provider,
    String? pluginPath,
    required String data,
    int timeoutMs = 30000,
    String? tell,
  }) async {
    final res = await send(
      'loadLinks',
      {
        'provider': provider,
        if (pluginPath != null && pluginPath.isNotEmpty) 'plugin': pluginPath,
        'data': data,
        'timeoutMs': timeoutMs,
        if (tell != null && tell.isNotEmpty) 'tell': tell,
      },
      timeoutSeconds: 150,
    );
    final result = unwrapResult(res);
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  static Future<void> stopLinks(String tell) async {
    try {
      await send('stopLinks', {'tell': tell}, timeoutSeconds: 10);
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> setLanguage(String language) async {
    final res = unwrapResult(await send('setLanguage', {'language': language}));
    return res is Map ? Map<String, dynamic>.from(res) : {};
  }

  static Future<Map<String, dynamic>> setRepositories(
    List<Map<String, dynamic>> repositories,
  ) async {
    final res = unwrapResult(
      await send('setRepositories', {'repositories': repositories}),
    );
    return res is Map ? Map<String, dynamic>.from(res) : {};
  }

  static Future<Map<String, dynamic>> openSettings(String pluginPath) =>
      send('openSettings', {'path': pluginPath});

  static Future<Map<String, dynamic>> uiAction({
    required int session,
    required int node,
    required String action,
    dynamic value,
  }) =>
      send('uiAction', {
        'session': session,
        'node': node,
        'action': action,
        if (value != null) 'value': value,
      });

  static Future<Map<String, dynamic>> closeUi({
    required int session,
    bool force = false,
  }) =>
      send('closeUi', {'session': session, 'force': force});

  static Future<List<Map<String, dynamic>>> pollEvents() async {
    final raw =
        await BridgeDispatcher().invokeMethod('cs3PollEvents', const {});
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is String && item.isNotEmpty) {
        try {
          final decoded = jsonDecode(item);
          if (decoded is Map) out.add(Map<String, dynamic>.from(decoded));
        } catch (_) {}
      } else if (item is Map) {
        out.add(Map<String, dynamic>.from(item));
      }
    }
    return out;
  }
}
