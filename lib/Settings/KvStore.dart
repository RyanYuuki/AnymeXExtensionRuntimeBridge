import 'dart:convert';

import 'package:isar_community/isar.dart';

import '../Logger.dart';
import '../anymex_extension_runtime_bridge.dart';

part 'KvStore.g.dart';

@collection
class KvEntry {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  late String key;

  late String value;
}

class KvStore {
  static Isar? get _isar {
    try {
      return AnymeXExtensionBridge.context.isar;
    } catch (_) {
      return null;
    }
  }

  static Future<void> set(String key, dynamic value) async {
    final isar = _isar;
    if (isar == null) return;
    try {
      await isar.writeTxn(() async {
        final existing =
            await isar.kvEntrys.filter().keyEqualTo(key).findFirst();

        final entry = existing ?? KvEntry();
        entry.key = key;
        entry.value = _encode(value);

        await isar.kvEntrys.put(entry);
      });
    } catch (e) {
      Logger.log('KvStore.set failed for "$key": $e');
    }
  }

  static void setSync(String key, dynamic value) {
    final isar = _isar;
    if (isar == null) return;
    try {
      isar.writeTxnSync(() {
        final existing = isar.kvEntrys.filter().keyEqualTo(key).findFirstSync();

        final entry = existing ?? KvEntry();
        entry.key = key;
        entry.value = _encode(value);

        isar.kvEntrys.putSync(entry);
      });
    } catch (e) {
      final isAsyncWriteBusy =
          e is IsarError && e.message.contains('async write transaction');
      if (!isAsyncWriteBusy) {
        Logger.log('KvStore.setSync failed for "$key": $e');
      }
      set(key, value);
    }
  }

  static T? get<T>(String key) {
    final isar = _isar;
    if (isar == null) return null;
    try {
      final entry = isar.kvEntrys.filter().keyEqualTo(key).findFirstSync();

      if (entry == null) return null;

      final decoded = _decode(entry.value);

      if (decoded is T) return decoded;

      if (decoded is List) {
        if (<String>[] is T || T.toString() == 'List<String>') {
          return decoded.map((e) => e is String ? e : e?.toString() ?? '').toList().cast<String>() as T;
        }
        if (<int>[] is T || T.toString() == 'List<int>') {
          return decoded.map((e) => e is int ? e : int.tryParse(e?.toString() ?? '') ?? 0).toList().cast<int>() as T;
        }
        if (<double>[] is T || T.toString() == 'List<double>') {
          return decoded.map((e) => e is double ? e : double.tryParse(e?.toString() ?? '') ?? 0.0).toList().cast<double>() as T;
        }
        if (<bool>[] is T || T.toString() == 'List<bool>') {
          return decoded.map((e) => e is bool ? e : e?.toString().toLowerCase() == 'true').toList().cast<bool>() as T;
        }
      }

      return decoded as T?;
    } catch (_) {
      return null;
    }
  }

  static Future<void> remove(String key) async {
    final isar = _isar;
    if (isar == null) return;
    try {
      await isar.writeTxn(() async {
        await isar.kvEntrys.filter().keyEqualTo(key).deleteAll();
      });
    } catch (_) {}
  }

  static String _encode(dynamic value) => jsonEncode(_wrap(value));

  static dynamic _decode(String raw) {
    final data = jsonDecode(raw);
    return _unwrap(data);
  }

  static Map<String, dynamic> _wrap(dynamic value) {
    if (value == null) return {'t': 'null', 'v': null};
    if (value is String) return {'t': 'string', 'v': value};
    if (value is int) return {'t': 'int', 'v': value};
    if (value is double) return {'t': 'double', 'v': value};
    if (value is bool) return {'t': 'bool', 'v': value};

    if (value is List) {
      return {
        't': 'list',
        'v': value.map(_wrap).toList(),
      };
    }

    throw UnsupportedError(
      'KvStore only supports primitive values and List<primitive>',
    );
  }

  static dynamic _unwrap(Map<String, dynamic> data) {
    final type = data['t'];
    final value = data['v'];

    switch (type) {
      case 'null':
        return null;
      case 'string':
      case 'int':
      case 'double':
      case 'bool':
        return value;
      case 'list':
        return (value as List)
            .map((e) => _unwrap(e as Map<String, dynamic>))
            .toList();
      default:
        throw StateError('Unknown stored type: $type');
    }
  }
}

T? getVal<T>(String key, {T? defaultValue}) {
  try {
    return KvStore.get<T>(key) ?? defaultValue;
  } catch (e) {
    Logger.log('Failed to get value for key "$key": $e');
    return defaultValue;
  }
}

void setVal(String key, dynamic value) async {
  try {
    await KvStore.set(key, value);
  } catch (e) {
    Logger.log('Failed to set value for key "$key": $e');
  }
}
