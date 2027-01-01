import 'dart:typed_data';
import 'package:flutter_qjs/flutter_qjs.dart';

class QuickJsBytecodeCache {
  static const int minCompileLength = 64 * 1024;
  static const int _maxEntries = 8;

  static final Map<String, Uint8List> _cache = {};

  static String escapeNonAscii(String input) {
    StringBuffer? buf;
    for (var i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      if (code >= 0x80) {
        buf ??= StringBuffer()..write(input.substring(0, i));
        buf.write('\\u');
        buf.write(code.toRadixString(16).padLeft(4, '0'));
      } else {
        buf?.writeCharCode(code);
      }
    }
    return buf?.toString() ?? input;
  }

  static void evalScript(
    QuickJsRuntime2 runtime,
    String cacheKey,
    String source, {
    String fileName = 'setup.js',
  }) {
    if (source.length < minCompileLength) {
      final res = runtime.evaluate(source, name: fileName);
      if (res.isError) {
        throw StateError('JS eval error in $fileName: ${res.stringResult}');
      }
      return;
    }

    var bytecode = _cache.remove(cacheKey);
    if (bytecode == null) {
      bytecode = runtime.compile(source, fileName);
      if (_cache.length >= _maxEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[cacheKey] = bytecode;

    final res = runtime.evaluateBytecode(bytecode);
    if (res.isError) {
      _cache.remove(cacheKey);
      final fallback = runtime.evaluate(source, name: fileName);
      if (fallback.isError) {
        throw StateError('JS eval error in $fileName: ${fallback.stringResult}');
      }
    }
  }

  static void clear() {
    _cache.clear();
  }
}
