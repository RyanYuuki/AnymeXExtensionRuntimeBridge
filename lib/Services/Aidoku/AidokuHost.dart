import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../../Engines/WasmEngine/WasmEngine.dart';
import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../Mangayomi/http/m_client.dart';

class AidokuNetRequest {
  String url = '';
  String method = 'GET';
  final Map<String, String> headers = {};
  Uint8List? body;
  int statusCode = 0;
  Uint8List responseBytes = Uint8List(0);
  Map<String, String> responseHeaders = {};
}

class AidokuHost {
  final String sourceId;
  final Future<Map<String, dynamic>> Function(
    String method,
    String url,
    Map<String, String> headers,
    Uint8List? body,
  )? netSendHandler;
  final Future<dynamic> Function(String key)? defaultsGetHandler;
  final void Function(String key, dynamic value)? defaultsSetHandler;
  final void Function(String message)? logHandler;

  http.Client? _httpClient;
  http.Client get _http => _httpClient ??= MClient.init();
  WasmEngine? engine;

  int _nextRid = 1;
  final Map<int, dynamic> _objects = {};
  final Map<int, AidokuNetRequest> _requests = {};

  AidokuHost(
    this.sourceId, {
    this.netSendHandler,
    this.defaultsGetHandler,
    this.defaultsSetHandler,
    this.logHandler,
  });

  void _log(String message) {
    final handler = logHandler;
    if (handler != null) {
      handler(message);
    } else {
      Logger.log(message);
    }
  }

  int store(dynamic value) {
    if (value == null) return -1;
    final rid = _nextRid++;
    _objects[rid] = value;
    return rid;
  }

  dynamic get(int rid) => _objects[rid];

  void remove(int rid) {
    _objects.remove(rid);
    _requests.remove(rid);
  }

  void clear() {
    _objects.clear();
    _requests.clear();
    _nextRid = 1;
  }

  String readStr(int ptr, int len) => engine?.readUtf8(ptr, len) ?? '';

  int _asInt(Object? v) => (v as num?)?.toInt() ?? 0;
  double _asDouble(Object? v) => (v as num?)?.toDouble() ?? 0.0;

  Map<String, Map<String, Object>> buildImports() {
    return {
      'env': {
        'abort': (List<Object?> args) {
          _log('Aidoku[$sourceId] Wasm abort');
          return null;
        },
        'print': (List<Object?> args) {
          final msg = readStr(_asInt(args[0]), _asInt(args[1]));
          _log('Aidoku[$sourceId]: $msg');
          return null;
        },
        'sleep': (List<Object?> args) async {
          final secs = _asInt(args[0]);
          await Future.delayed(Duration(seconds: secs.clamp(0, 10)));
          return null;
        },
        'send_partial_result': (List<Object?> args) => null,
      },
      'std': {
        'copy': (List<Object?> args) {
          final val = get(_asInt(args[0]));
          if (val is List) return store(List<dynamic>.from(val));
          if (val is Map) return store(Map<String, dynamic>.from(val));
          return store(val);
        },
        'destroy': (List<Object?> args) {
          remove(_asInt(args[0]));
          return null;
        },
        'buffer_len': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is Uint8List) return v.length;
          if (v is String) return utf8.encode(v).length;
          return -1;
        },
        'read_buffer': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final Uint8List bytes;
          if (v is Uint8List) {
            bytes = v;
          } else if (v is String) {
            bytes = Uint8List.fromList(utf8.encode(v));
          } else {
            return -1;
          }
          final size = _asInt(args[2]);
          if (size > bytes.length) return -3;
          engine?.writeBytes(
            _asInt(args[1]),
            size == bytes.length ? bytes : Uint8List.sublistView(bytes, 0, size),
          );
          return 0;
        },
        'current_date': (List<Object?> args) =>
            DateTime.now().millisecondsSinceEpoch / 1000.0,
        'utc_offset': (List<Object?> args) =>
            -DateTime.now().timeZoneOffset.inSeconds,
        'parse_date': (List<Object?> args) {
          final str = readStr(_asInt(args[0]), _asInt(args[1]));
          final parsed = DateTime.tryParse(str);
          if (parsed == null) return -5.0;
          return parsed.millisecondsSinceEpoch / 1000.0;
        },
        'create_null': (List<Object?> args) => -1,
        'create_int': (List<Object?> args) => store(_asInt(args[0])),
        'create_float': (List<Object?> args) => store(_asDouble(args[0])),
        'create_string': (List<Object?> args) =>
            store(readStr(_asInt(args[0]), _asInt(args[1]))),
        'create_bool': (List<Object?> args) => store(_asInt(args[0]) != 0),
        'create_array': (List<Object?> args) => store(<dynamic>[]),
        'create_object': (List<Object?> args) => store(<String, dynamic>{}),
        'create_date': (List<Object?> args) =>
            store(DateTime.fromMillisecondsSinceEpoch((_asDouble(args[0]) * 1000).toInt())),
        'typeof': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v == null) return 0;
          if (v is int) return 1;
          if (v is double) return 2;
          if (v is String) return 3;
          if (v is bool) return 4;
          if (v is List) return 5;
          if (v is Map) return 6;
          if (v is DateTime) return 7;
          return 8;
        },
        'string_len': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          return v is String ? utf8.encode(v).length : 0;
        },
        'read_string': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is! String) return null;
          final bytes = Uint8List.fromList(utf8.encode(v));
          final len = _asInt(args[2]).clamp(0, bytes.length);
          engine?.writeBytes(
            _asInt(args[1]),
            len == bytes.length ? bytes : Uint8List.sublistView(bytes, 0, len),
          );
          return null;
        },
        'read_int': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is num) return v.toInt();
          if (v is bool) return v ? 1 : 0;
          if (v is String) return int.tryParse(v) ?? 0;
          return 0;
        },
        'read_float': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is num) return v.toDouble();
          if (v is String) return double.tryParse(v) ?? 0.0;
          return 0.0;
        },
        'read_bool': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is bool) return v ? 1 : 0;
          if (v is num) return v != 0 ? 1 : 0;
          return 0;
        },
        'read_date': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is DateTime) return v.millisecondsSinceEpoch / 1000.0;
          return -1.0;
        },
        'read_date_string': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is! String) return -1.0;
          return (DateTime.tryParse(v)?.millisecondsSinceEpoch ?? -1000) / 1000.0;
        },
        'array_len': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          return v is List ? v.length : 0;
        },
        'array_get': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final idx = _asInt(args[1]);
          if (v is List && idx >= 0 && idx < v.length) return store(v[idx]);
          return -1;
        },
        'array_set': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final idx = _asInt(args[1]);
          if (v is List && idx >= 0 && idx < v.length) {
            v[idx] = get(_asInt(args[2]));
          }
          return null;
        },
        'array_append': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is List) v.add(get(_asInt(args[1])));
          return null;
        },
        'array_remove': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final idx = _asInt(args[1]);
          if (v is List && idx >= 0 && idx < v.length) v.removeAt(idx);
          return null;
        },
        'object_len': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          return v is Map ? v.length : 0;
        },
        'object_keys': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is Map) return store(v.keys.map((k) => k.toString()).toList());
          return store(<dynamic>[]);
        },
        'object_values': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          if (v is Map) return store(v.values.toList());
          return store(<dynamic>[]);
        },
        'object_get': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final key = readStr(_asInt(args[1]), _asInt(args[2]));
          if (v is Map && v.containsKey(key)) return store(v[key]);
          return -1;
        },
        'object_set': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final key = readStr(_asInt(args[1]), _asInt(args[2]));
          if (v is Map) v[key] = get(_asInt(args[3]));
          return null;
        },
        'object_remove': (List<Object?> args) {
          final v = get(_asInt(args[0]));
          final key = readStr(_asInt(args[1]), _asInt(args[2]));
          if (v is Map) v.remove(key);
          return null;
        },
        'print': (List<Object?> args) {
          Logger.log('Aidoku[$sourceId]: ${get(_asInt(args[0]))}');
          return null;
        },
      },
      'aidoku': {
        'create_manga': (List<Object?> args) {
          final id = readStr(_asInt(args[0]), _asInt(args[1]));
          final cover = readStr(_asInt(args[2]), _asInt(args[3]));
          final title = readStr(_asInt(args[4]), _asInt(args[5]));
          final author = readStr(_asInt(args[6]), _asInt(args[7]));
          final artist = readStr(_asInt(args[8]), _asInt(args[9]));
          final description = readStr(_asInt(args[10]), _asInt(args[11]));
          final url = readStr(_asInt(args[12]), _asInt(args[13]));
          final categories = get(_asInt(args[14]));
          final status = _asInt(args[16]);
          return store({
            'id': id,
            'cover': cover,
            'title': title,
            'author': author,
            'artist': artist,
            'description': description,
            'url': url.isNotEmpty ? url : id,
            'genre': categories is List ? categories.map((e) => e.toString()).toList() : <String>[],
            'status': status,
          });
        },
        'create_manga_result': (List<Object?> args) {
          final arr = get(_asInt(args[0]));
          final hasMore = _asInt(args[1]) != 0;
          return store({
            'manga': arr is List ? arr : <dynamic>[],
            'hasMore': hasMore,
          });
        },
        'create_chapter': (List<Object?> args) {
          final id = readStr(_asInt(args[0]), _asInt(args[1]));
          final title = readStr(_asInt(args[2]), _asInt(args[3]));
          final vol = _asDouble(args[4]);
          final ch = _asDouble(args[5]);
          final date = _asDouble(args[6]);
          final scanlator = readStr(_asInt(args[7]), _asInt(args[8]));
          final url = readStr(_asInt(args[9]), _asInt(args[10]));
          return store({
            'id': id,
            'name': title.isNotEmpty ? title : (ch >= 0 ? 'Chapter ${ch == ch.roundToDouble() ? ch.toInt() : ch}' : 'Chapter'),
            'url': url.isNotEmpty ? url : id,
            'episode_number': ch >= 0 ? ch : (vol >= 0 ? vol : 0),
            'scanlator': scanlator,
            'date_upload': date > 0 ? (date * 1000).toInt().toString() : '',
          });
        },
        'create_page': (List<Object?> args) {
          final idx = _asInt(args[0]);
          final url = readStr(_asInt(args[1]), _asInt(args[2]));
          final base64Str = readStr(_asInt(args[3]), _asInt(args[4]));
          return store({
            'index': idx,
            'url': url.isNotEmpty ? url : (base64Str.isNotEmpty ? 'data:image/png;base64,$base64Str' : ''),
          });
        },
        'create_deeplink': (List<Object?> args) => store(<String, dynamic>{}),
      },
      'net': {
        'init': (List<Object?> args) {
          final methodIdx = _asInt(args[0]);
          const methods = ['GET', 'POST', 'PUT', 'HEAD', 'DELETE', 'PATCH', 'OPTIONS', 'CONNECT', 'TRACE'];
          final req = AidokuNetRequest()
            ..method = methodIdx >= 0 && methodIdx < methods.length ? methods[methodIdx] : 'GET';
          final rid = store(req);
          _requests[rid] = req;
          return rid;
        },
        'send': (List<Object?> args) async {
          final req = _requests[_asInt(args[0])];
          if (req == null || req.url.isEmpty) return -1;
          final handler = netSendHandler;
          if (handler != null) {
            try {
              final result = await handler(
                req.method,
                req.url,
                req.headers,
                req.body,
              );
              req.statusCode = (result['statusCode'] as num?)?.toInt() ?? 500;
              final rawBytes = result['bodyBytes'];
              if (rawBytes is Uint8List) {
                req.responseBytes = rawBytes;
              } else if (rawBytes is List<int>) {
                req.responseBytes = Uint8List.fromList(rawBytes);
              } else {
                req.responseBytes = Uint8List(0);
              }
              final rawHeaders = result['headers'];
              if (rawHeaders is Map) {
                req.responseHeaders = rawHeaders.map(
                  (k, v) => MapEntry(k.toString(), v.toString()),
                );
              } else {
                req.responseHeaders = {};
              }
              return (result['code'] as num?)?.toInt() ?? 0;
            } catch (e) {
              _log('Aidoku[$sourceId] net.send error: $e');
              req.statusCode = 500;
              return -10;
            }
          }
          try {
            final httpReq = http.Request(req.method, Uri.parse(req.url));
            httpReq.headers.addAll(req.headers);
            if (!httpReq.headers.containsKey('User-Agent')) {
              httpReq.headers['User-Agent'] =
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
            }
            if (req.body != null) {
              httpReq.bodyBytes = req.body!;
            }
            final streamed = await _http.send(httpReq);
            final resp = await http.Response.fromStream(streamed);
            req.statusCode = resp.statusCode;
            req.responseBytes = resp.bodyBytes;
            req.responseHeaders = resp.headers;
            return 0;
          } catch (e) {
            _log('Aidoku[$sourceId] net.send error: $e');
            req.statusCode = 500;
            return -10;
          }
        },
        'close': (List<Object?> args) {
          remove(_asInt(args[0]));
          return 0;
        },
        'set_url': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          req.url = readStr(_asInt(args[1]), _asInt(args[2]));
          return 0;
        },
        'set_header': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final k = readStr(_asInt(args[1]), _asInt(args[2]));
          final v = readStr(_asInt(args[3]), _asInt(args[4]));
          req.headers[k] = v;
          return 0;
        },
        'set_body': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final ptr = _asInt(args[1]);
          final len = _asInt(args[2]);
          if (engine != null && len > 0) {
            req.body = Uint8List.fromList(engine!.readBytes(ptr, len));
          }
          return 0;
        },
        'set_rate_limit': (List<Object?> args) => 0,
        'set_rate_limit_period': (List<Object?> args) => 0,
        'get_url': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          return req != null ? store(req.url) : -1;
        },
        'get_data_size': (List<Object?> args) {
          return _requests[_asInt(args[0])]?.responseBytes.length ?? 0;
        },
        'data_len': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          return req.responseBytes.length;
        },
        'get_data': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final len = _asInt(args[2]).clamp(0, req.responseBytes.length);
          engine?.writeBytes(
            _asInt(args[1]),
            len == req.responseBytes.length
                ? req.responseBytes
                : Uint8List.sublistView(req.responseBytes, 0, len),
          );
          return 0;
        },
        'read_data': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final size = _asInt(args[2]);
          if (size > req.responseBytes.length) return -11;
          engine?.writeBytes(
            _asInt(args[1]),
            size == req.responseBytes.length
                ? req.responseBytes
                : Uint8List.sublistView(req.responseBytes, 0, size),
          );
          return 0;
        },
        'get_header': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          final key = readStr(_asInt(args[1]), _asInt(args[2])).toLowerCase();
          if (req == null) return -1;
          for (final e in req.responseHeaders.entries) {
            if (e.key.toLowerCase() == key) return store(e.value);
          }
          return -1;
        },
        'get_status_code': (List<Object?> args) {
          return _requests[_asInt(args[0])]?.statusCode ?? 0;
        },
        'json': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          try {
            return store(jsonDecode(utf8.decode(req.responseBytes, allowMalformed: true)));
          } catch (_) {
            return -1;
          }
        },
        'html': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final doc = html_parser.parse(utf8.decode(req.responseBytes, allowMalformed: true));
          return store(doc);
        },
        'modify_image_request': (List<Object?> args) => null,
        'cloudflare': (List<Object?> args) => null,
      },
      'html': {
        'parse': (List<Object?> args) {
          final html = readStr(_asInt(args[0]), _asInt(args[1]));
          return store(html_parser.parse(html));
        },
        'parse_fragment': (List<Object?> args) {
          final html = readStr(_asInt(args[0]), _asInt(args[1]));
          return store(html_parser.parseFragment(html));
        },
        'select': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final sel = readStr(_asInt(args[1]), _asInt(args[2]));
          try {
            if (node is dom.Document) return store(node.querySelectorAll(sel));
            if (node is dom.DocumentFragment) return store(node.querySelectorAll(sel));
            if (node is dom.Element) return store(node.querySelectorAll(sel));
            if (node is List<dom.Element>) {
              final out = <dom.Element>[];
              for (final e in node) {
                out.addAll(e.querySelectorAll(sel));
              }
              return store(out);
            }
          } catch (_) {}
          return store(<dom.Element>[]);
        },
        'attr': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final attrName = readStr(_asInt(args[1]), _asInt(args[2]));
          if (node is dom.Element) return store(node.attributes[attrName] ?? '');
          if (node is List<dom.Element> && node.isNotEmpty) {
            return store(node.first.attributes[attrName] ?? '');
          }
          return store('');
        },
        'text': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.text.trim());
          if (node is List<dom.Element>) return store(node.map((e) => e.text.trim()).join(' '));
          if (node is dom.Document) return store(node.body?.text.trim() ?? '');
          return store('');
        },
        'untrimmed_text': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.text);
          if (node is List<dom.Element>) return store(node.map((e) => e.text).join());
          return store('');
        },
        'html': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.innerHtml);
          if (node is List<dom.Element> && node.isNotEmpty) return store(node.first.innerHtml);
          return store('');
        },
        'outer_html': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.outerHtml);
          if (node is List<dom.Element> && node.isNotEmpty) return store(node.first.outerHtml);
          return store('');
        },
        'id': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.id);
          return store('');
        },
        'class_name': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.className);
          return store('');
        },
        'has_class': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final cls = readStr(_asInt(args[1]), _asInt(args[2]));
          if (node is dom.Element) return node.classes.contains(cls) ? 1 : 0;
          return 0;
        },
        'has_attr': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final attrName = readStr(_asInt(args[1]), _asInt(args[2]));
          if (node is dom.Element) return node.attributes.containsKey(attrName) ? 1 : 0;
          return 0;
        },
        'first': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List<dom.Element> && node.isNotEmpty) return store(node.first);
          return -1;
        },
        'last': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List<dom.Element> && node.isNotEmpty) return store(node.last);
          return -1;
        },
        'next': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element && node.nextElementSibling != null) {
            return store(node.nextElementSibling);
          }
          return -1;
        },
        'previous': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element && node.previousElementSibling != null) {
            return store(node.previousElementSibling);
          }
          return -1;
        },
        'parent': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element && node.parent != null) return store(node.parent);
          return -1;
        },
        'children': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.children);
          return store(<dom.Element>[]);
        },
        'array': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List<dom.Element>) return store(List<dynamic>.from(node));
          if (node is dom.Element) return store(<dynamic>[node]);
          return store(<dynamic>[]);
        },
        'remove': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) node.remove();
          return 0;
        },
      },
      'json': {
        'parse': (List<Object?> args) {
          final ptr = _asInt(args[0]);
          final len = _asInt(args[1]);
          try {
            return store(jsonDecode(readStr(ptr, len)));
          } catch (_) {
            return -1;
          }
        },
      },
      'defaults': {
        'get': (List<Object?> args) async {
          final key = readStr(_asInt(args[0]), _asInt(args[1]));
          final getter = defaultsGetHandler;
          final val = getter != null
              ? await getter(key)
              : getVal<dynamic>('aidoku_pref_${sourceId}_$key');
          return val != null ? store(val) : -1;
        },
        'set': (List<Object?> args) {
          final key = readStr(_asInt(args[0]), _asInt(args[1]));
          final value = get(_asInt(args[2]));
          final setter = defaultsSetHandler;
          if (setter != null) {
            setter(key, value);
          } else {
            setVal('aidoku_pref_${sourceId}_$key', value);
          }
          return 0;
        },
      },
    };
  }
}
