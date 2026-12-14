import 'dart:convert';
import 'dart:typed_data';
import 'package:wasd/wasd.dart';

class WasmEngine {
  final Module module;
  late final Instance instance;
  Memory? _memory;

  WasmEngine._(this.module);

  static Future<WasmEngine> instantiate(
    Uint8List wasmBytes,
    Map<String, Map<String, Object>> rawImports,
  ) async {
    final buffer = wasmBytes.buffer;
    final module = Module(buffer);
    final engine = WasmEngine._(module);

    final Imports imports = {};
    for (final entry in rawImports.entries) {
      final nsMap = <String, ImportValue<Object>>{};
      for (final fnEntry in entry.value.entries) {
        final val = fnEntry.value;
        if (val is ImportValue<Object>) {
          nsMap[fnEntry.key] = val;
        } else if (val is WasmFunction) {
          nsMap[fnEntry.key] = ImportExportKind.function(val);
        }
      }
      imports[entry.key] = nsMap;
    }

    for (final desc in Module.imports(module)) {
      final ns = imports.putIfAbsent(desc.module, () => {});
      if (!ns.containsKey(desc.name)) {
        if (desc.kind == ImportExportKind.function) {
          ns[desc.name] = ImportExportKind.function((List<Object?> args) => 0);
        } else if (desc.kind == ImportExportKind.memory) {
          final mem = Memory(const MemoryDescriptor(initial: 16));
          ns[desc.name] = ImportExportKind.memory(mem);
        } else if (desc.kind == ImportExportKind.global) {
          ns[desc.name] = ImportExportKind.global(
            Global<Int32, int>(
              const GlobalDescriptor<Int32, int>(
                  value: ValueKind.i32, mutable: true),
              0,
            ),
          );
        } else if (desc.kind == ImportExportKind.table) {
          ns[desc.name] = ImportExportKind.table(
            Table<FuncRef, Function?>(
              const TableDescriptor<FuncRef, Function?>(TableKind.funcref, 16),
            ),
          );
        }
      }
    }

    engine.instance = await WebAssembly.instantiateModule(module, imports);
    final memExport = engine.instance.exports['memory'];
    if (memExport is MemoryImportExportValue) {
      engine._memory = memExport.ref;
    } else if (imports['env']?['memory'] is MemoryImportExportValue) {
      engine._memory = (imports['env']!['memory'] as MemoryImportExportValue).ref;
    }
    return engine;
  }

  Memory? get memory => _memory;

  bool hasExport(String name) => instance.exports.containsKey(name);

  Future<Object?> call(String name, [List<Object?> args = const []]) async {
    final exp = instance.exports[name];
    if (exp == null) {
      throw StateError('Wasm export not found: $name');
    }
    final fn = exp.ref;
    if (fn is Function) {
      final res = Function.apply(fn, [args]);
      if (res is Future) {
        return await res;
      }
      return res;
    }
    throw StateError('Wasm export $name is not a function');
  }

  Uint8List readBytes(int ptr, int len) {
    final mem = _memory;
    if (mem == null || ptr < 0 || len <= 0) return Uint8List(0);
    final view = mem.buffer.asUint8List();
    if (ptr + len > view.length) {
      final safeLen = (view.length - ptr).clamp(0, view.length);
      return Uint8List.fromList(view.sublist(ptr, ptr + safeLen));
    }
    return Uint8List.fromList(view.sublist(ptr, ptr + len));
  }

  String readUtf8(int ptr, int len) {
    if (ptr <= 0 || len <= 0) return '';
    return utf8.decode(readBytes(ptr, len), allowMalformed: true);
  }

  void writeBytes(int ptr, Uint8List data) {
    final mem = _memory;
    if (mem == null || ptr < 0) return;
    final view = mem.buffer.asUint8List();
    if (ptr + data.length <= view.length) {
      view.setRange(ptr, ptr + data.length, data);
    }
  }

  int readInt32(int ptr) {
    final mem = _memory;
    if (mem == null || ptr < 0) return 0;
    return mem.buffer.asByteData().getInt32(ptr, Endian.little);
  }

  void writeInt32(int ptr, int value) {
    final mem = _memory;
    if (mem == null || ptr < 0) return;
    mem.buffer.asByteData().setInt32(ptr, value, Endian.little);
  }
}
