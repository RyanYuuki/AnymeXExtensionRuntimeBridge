import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../Engines/WasmEngine/WasmEngine.dart';
import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../Mangayomi/http/m_client.dart';

class AidokuNetRequest {
  String url = '';
  String finalUrl = '';
  String method = 'GET';
  final Map<String, String> headers = {};
  Uint8List? body;
  bool sent = false;
  int statusCode = 0;
  Uint8List responseBytes = Uint8List(0);
  Map<String, String> responseHeaders = {};
}

class AidokuHost {
  static final Expando<String> _nodeBaseUri = Expando<String>('aidokuBaseUri');
  static const List<String> _methods = [
    'GET',
    'POST',
    'PUT',
    'HEAD',
    'DELETE',
    'PATCH',
    'OPTIONS',
    'CONNECT',
    'TRACE',
  ];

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
  final void Function(Uint8List data)? partialResultHandler;

  http.Client? _httpClient;
  http.Client get _http => _httpClient ??= MClient.init();
  WasmEngine? engine;
  String _lastLogMessage = '';
  int _ratePermits = 0;
  int _ratePeriodMs = 0;
  final List<int> _requestTimestamps = [];

  int _nextRid = 1;
  final Map<int, dynamic> _objects = {};
  final Map<int, AidokuNetRequest> _requests = {};

  AidokuHost(
    this.sourceId, {
    this.netSendHandler,
    this.defaultsGetHandler,
    this.defaultsSetHandler,
    this.logHandler,
    this.partialResultHandler,
  });

  void closeHttpClient() {
    _httpClient?.close();
    _httpClient = null;
  }

  void _setBaseUri(Object? node, String baseUri) {
    if (node is dom.Node && baseUri.isNotEmpty) {
      _nodeBaseUri[node] = baseUri;
    }
  }

  String _getBaseUri(Object? node) {
    if (node is! dom.Node) return '';
    dom.Node? curr = node;
    while (curr != null) {
      final b = _nodeBaseUri[curr];
      if (b != null && b.isNotEmpty) return b;
      curr = curr.parentNode;
    }
    return '';
  }

  String _resolveAbsUrl(dom.Element el, String attrName) {
    final raw = el.attributes[attrName];
    if (raw == null) return '';
    if (raw.isEmpty) return '';
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme) return raw;
    final base = _getBaseUri(el);
    if (base.isEmpty) return raw;
    final baseUri = Uri.tryParse(base);
    if (baseUri == null) return raw;
    try {
      return baseUri.resolve(raw).toString();
    } catch (_) {
      return raw;
    }
  }

  Future<void> _awaitRateLimit() async {
    if (_ratePermits <= 0 || _ratePeriodMs <= 0) return;
    while (true) {
      final now = DateTime.now().millisecondsSinceEpoch;
      _requestTimestamps.removeWhere((t) => now - t >= _ratePeriodMs);
      if (_requestTimestamps.length < _ratePermits) {
        _requestTimestamps.add(now);
        return;
      }
      final waitMs = _ratePeriodMs - (now - _requestTimestamps.first);
      if (waitMs > 0) {
        await Future.delayed(Duration(milliseconds: waitMs));
      }
    }
  }

  Uint8List _readEncodedBuffer(int ptr) {
    final eng = engine;
    if (eng == null || ptr <= 0) return Uint8List(0);
    final totalLen = eng.readInt32(ptr);
    if (totalLen <= 8) return Uint8List(0);
    return Uint8List.fromList(eng.readBytes(ptr + 8, totalLen - 8));
  }

  List<dom.Element> _singleElements(Object? node) {
    if (node is dom.Element) return [node];
    if (node is dom.Document) {
      return node.documentElement != null ? [node.documentElement!] : const [];
    }
    if (node is dom.DocumentFragment) return node.children;
    if (node is List<dom.Element>) return node;
    if (node is List) return node.whereType<dom.Element>().toList();
    return const [];
  }

  Future<int> _executeRequest(AidokuNetRequest req) async {
    if (req.url.isEmpty) return -9;
    await _awaitRateLimit();
    final handler = netSendHandler;
    if (handler != null) {
      try {
        final result = await handler(
          req.method,
          req.url,
          req.headers,
          req.body,
        );
        final code = (result['code'] as num?)?.toInt() ?? 0;
        if (code != 0) {
          req.sent = false;
          return code;
        }
        req.sent = true;
        req.statusCode = (result['statusCode'] as num?)?.toInt() ?? 0;
        final finalUrl = result['finalUrl']?.toString() ?? '';
        req.finalUrl = finalUrl.isNotEmpty ? finalUrl : req.url;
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
        return 0;
      } catch (e) {
        _log('Aidoku[$sourceId] net.send error: $e');
        req.sent = false;
        return -10;
      }
    }
    try {
      final httpReq = http.Request(req.method, Uri.parse(req.url));
      httpReq.headers.addAll(req.headers);
      final hasUa = httpReq.headers.keys.any((k) => k.toLowerCase() == 'user-agent');
      if (!hasUa) {
        httpReq.headers['User-Agent'] =
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
      }
      if (req.body != null && req.body!.isNotEmpty) {
        httpReq.bodyBytes = req.body!;
      }
      final streamed = await _http.send(httpReq);
      final resp = await http.Response.fromStream(streamed);
      req.sent = true;
      req.statusCode = resp.statusCode;
      req.finalUrl = resp.request?.url.toString() ?? req.url;
      req.responseBytes = resp.bodyBytes;
      req.responseHeaders = resp.headers;
      return 0;
    } catch (e) {
      _log('Aidoku[$sourceId] net.send error: $e');
      req.sent = false;
      return -10;
    }
  }

  static String _escapeHtml(String s) {
    return s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  static String _unescapeHtml(String s) {
    return html_parser.parseFragment(s).text ?? s;
  }

  static double _parseDateWithFormat(
    String text,
    String format,
    String locale,
    String zone,
  ) {
    if (text.trim().isEmpty) return -5.0;
    DateTime? parsed;
    if (format.isNotEmpty) {
      try {
        final effectiveLocale = locale.isNotEmpty ? locale.replaceAll('-', '_') : null;
        final df = DateFormat(format, effectiveLocale);
        parsed = df.parseLoose(text, zone.toUpperCase() == 'UTC' || zone.toUpperCase() == 'GMT');
      } catch (_) {
        try {
          parsed = DateFormat(format).parseLoose(text, zone.toUpperCase() == 'UTC');
        } catch (_) {}
      }
    }
    parsed ??= DateTime.tryParse(text);
    if (parsed == null) return -5.0;
    return parsed.millisecondsSinceEpoch / 1000.0;
  }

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
          final msg = _lastLogMessage.isNotEmpty ? _lastLogMessage : 'Wasm abort';
          _log('Aidoku[$sourceId] Wasm abort: $msg');
          throw StateError('Aidoku abort: $msg');
        },
        'print': (List<Object?> args) {
          final msg = readStr(_asInt(args[0]), _asInt(args[1]));
          _lastLogMessage = msg;
          _log('Aidoku[$sourceId]: $msg');
          return 0;
        },
        'sleep': (List<Object?> args) async {
          final secs = _asInt(args[0]);
          await Future.delayed(Duration(seconds: secs.clamp(0, 30)));
          return 0;
        },
        'send_partial_result': (List<Object?> args) {
          final data = _readEncodedBuffer(_asInt(args[0]));
          if (data.isNotEmpty) {
            partialResultHandler?.call(data);
          }
          return 0;
        },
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
          return 0;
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
          if (size < 0) return -1;
          final safeSize = size > bytes.length ? bytes.length : size;
          engine?.writeBytes(
            _asInt(args[1]),
            safeSize == bytes.length ? bytes : Uint8List.sublistView(bytes, 0, safeSize),
          );
          return 0;
        },
        'current_date': (List<Object?> args) =>
            DateTime.now().millisecondsSinceEpoch / 1000.0,
        'utc_offset': (List<Object?> args) =>
            -DateTime.now().timeZoneOffset.inSeconds,
        'parse_date': (List<Object?> args) {
          final str = readStr(_asInt(args[0]), _asInt(args[1]));
          final fmt = args.length >= 4 ? readStr(_asInt(args[2]), _asInt(args[3])) : '';
          final locale = args.length >= 6 ? readStr(_asInt(args[4]), _asInt(args[5])) : '';
          final zone = args.length >= 8 ? readStr(_asInt(args[6]), _asInt(args[7])) : '';
          return _parseDateWithFormat(str, fmt, locale, zone);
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
          final req = AidokuNetRequest()
            ..method = methodIdx >= 0 && methodIdx < _methods.length
                ? _methods[methodIdx]
                : 'GET';
          final rid = store(req);
          _requests[rid] = req;
          return rid;
        },
        'send': (List<Object?> args) async {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          return await _executeRequest(req);
        },
        'send_all': (List<Object?> args) async {
          final eng = engine;
          if (eng == null) return -1;
          final arrPtr = _asInt(args[0]);
          final count = _asInt(args[1]);
          if (count <= 0) return 0;
          final rids = List<int>.generate(count, (i) => eng.readInt32(arrPtr + i * 4));
          final codes = await Future.wait(rids.map((rid) async {
            final req = _requests[rid];
            if (req == null) return -1;
            return await _executeRequest(req);
          }));
          var allOk = true;
          for (var i = 0; i < count; i++) {
            if (codes[i] != 0) {
              allOk = false;
            }
            eng.writeInt32(arrPtr + i * 4, codes[i]);
          }
          return allOk ? 0 : -10;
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
          final lower = k.toLowerCase();
          req.headers.removeWhere((ek, _) => ek.toLowerCase() == lower);
          req.headers[k] = v;
          return 0;
        },
        'set_body': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -1;
          final ptr = _asInt(args[1]);
          final len = _asInt(args[2]);
          if (len <= 0) {
            req.body = null;
          } else if (engine != null) {
            req.body = Uint8List.fromList(engine!.readBytes(ptr, len));
          }
          return 0;
        },
        'set_timeout': (List<Object?> args) => 0,
        'set_rate_limit': (List<Object?> args) {
          final permits = _asInt(args[0]);
          final unit = args.length > 1 ? _asInt(args[1]) : 0;
          final mult = switch (unit) {
            1 => 60000,
            2 => 3600000,
            _ => 1000,
          };
          _ratePermits = permits;
          _ratePeriodMs = mult;
          return 0;
        },
        'set_rate_limit_period': (List<Object?> args) {
          _ratePeriodMs = _asInt(args[0]) * 1000;
          return 0;
        },
        'get_url': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null) return -9;
          final out = req.finalUrl.isNotEmpty ? req.finalUrl : req.url;
          return out.isNotEmpty ? store(out) : -9;
        },
        'get_data_size': (List<Object?> args) {
          return _requests[_asInt(args[0])]?.responseBytes.length ?? 0;
        },
        'data_len': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null || !req.sent) return -8;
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
          if (req == null || !req.sent) return -8;
          final size = _asInt(args[2]);
          if (size < 0) return -8;
          final safeSize = size > req.responseBytes.length ? req.responseBytes.length : size;
          engine?.writeBytes(
            _asInt(args[1]),
            safeSize == req.responseBytes.length
                ? req.responseBytes
                : Uint8List.sublistView(req.responseBytes, 0, safeSize),
          );
          return 0;
        },
        'get_header': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          final key = readStr(_asInt(args[1]), _asInt(args[2])).toLowerCase();
          if (req == null || !req.sent) return -7;
          for (final e in req.responseHeaders.entries) {
            if (e.key.toLowerCase() == key) return store(e.value);
          }
          return -7;
        },
        'get_status_code': (List<Object?> args) {
          final req = _requests[_asInt(args[0])];
          if (req == null || !req.sent) return -8;
          return req.statusCode;
        },
        'get_image': (List<Object?> args) => -12,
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
          if (!req.sent) return -8;
          final doc = html_parser.parse(utf8.decode(req.responseBytes, allowMalformed: true));
          final base = req.finalUrl.isNotEmpty ? req.finalUrl : req.url;
          _setBaseUri(doc, base);
          return store(doc);
        },
        'modify_image_request': (List<Object?> args) => null,
        'cloudflare': (List<Object?> args) => null,
      },
      'html': {
        'parse': (List<Object?> args) {
          final html = readStr(_asInt(args[0]), _asInt(args[1]));
          final base = args.length >= 4 ? readStr(_asInt(args[2]), _asInt(args[3])) : '';
          final doc = html_parser.parse(html);
          _setBaseUri(doc, base);
          return store(doc);
        },
        'parse_fragment': (List<Object?> args) {
          final html = readStr(_asInt(args[0]), _asInt(args[1]));
          final base = args.length >= 4 ? readStr(_asInt(args[2]), _asInt(args[3])) : '';
          final frag = html_parser.parseFragment(html);
          _setBaseUri(frag, base);
          return store(frag);
        },
        'escape': (List<Object?> args) =>
            store(_escapeHtml(readStr(_asInt(args[0]), _asInt(args[1])))),
        'unescape': (List<Object?> args) =>
            store(_unescapeHtml(readStr(_asInt(args[0]), _asInt(args[1])))),
        'kind': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Document) return 0;
          if (node is dom.Element) return 1;
          if (node is dom.Text) return 2;
          if (node is dom.Comment) return 3;
          if (node is dom.DocumentFragment) return 4;
          return -1;
        },
        'select': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final sel = readStr(_asInt(args[1]), _asInt(args[2]));
          try {
            final seen = <dom.Element>{};
            final out = <dom.Element>[];
            void addAll(Iterable<dom.Element> els) {
              for (final el in els) {
                if (seen.add(el)) out.add(el);
              }
            }
            if (node is dom.Document) {
              addAll(node.querySelectorAll(sel));
            } else if (node is dom.DocumentFragment) {
              addAll(node.querySelectorAll(sel));
            } else if (node is dom.Element) {
              addAll(node.querySelectorAll(sel));
            } else if (node is List) {
              for (final item in node) {
                if (item is dom.Element) {
                  addAll(item.querySelectorAll(sel));
                }
              }
            }
            return store(out);
          } catch (_) {
            return -4;
          }
        },
        'select_first': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final sel = readStr(_asInt(args[1]), _asInt(args[2]));
          try {
            dom.Element? found;
            if (node is dom.Document) {
              found = node.querySelector(sel);
            } else if (node is dom.DocumentFragment) {
              found = node.querySelector(sel);
            } else if (node is dom.Element) {
              found = node.querySelector(sel);
            } else if (node is List) {
              for (final item in node) {
                if (item is dom.Element) {
                  found = item.querySelector(sel);
                  if (found != null) break;
                }
              }
            }
            return found != null ? store(found) : -5;
          } catch (_) {
            return -4;
          }
        },
        'size': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List) return node.length;
          if (node is dom.Node) return 1;
          return -1;
        },
        'get': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final idx = _asInt(args[1]);
          if (node is List && idx >= 0 && idx < node.length) {
            return store(node[idx]);
          }
          if (node is dom.Node && idx == 0) return store(node);
          return -5;
        },
        'attr': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final attrName = readStr(_asInt(args[1]), _asInt(args[2]));
          final els = _singleElements(node);
          if (els.isEmpty) return store('');
          final el = els.first;
          if (attrName.startsWith('abs:')) {
            return store(_resolveAbsUrl(el, attrName.substring(4)));
          }
          return store(el.attributes[attrName] ?? '');
        },
        'text': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.text.trim());
          if (node is dom.Text) return store(node.text.trim());
          if (node is dom.Document) return store(node.body?.text.trim() ?? '');
          if (node is dom.DocumentFragment) return store(node.text?.trim() ?? '');
          if (node is List) {
            return store(node
                .whereType<dom.Node>()
                .map((e) => (e.text ?? '').trim())
                .where((s) => s.isNotEmpty)
                .join(' '));
          }
          return store('');
        },
        'untrimmed_text': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.text);
          if (node is dom.Text) return store(node.text);
          if (node is dom.Document) return store(node.body?.text ?? '');
          if (node is dom.DocumentFragment) return store(node.text ?? '');
          if (node is List) {
            return store(node.whereType<dom.Node>().map((e) => e.text ?? '').join());
          }
          return store('');
        },
        'own_text': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final els = _singleElements(node);
          if (els.isEmpty) return store('');
          final buf = StringBuffer();
          for (final child in els.first.nodes) {
            if (child is dom.Text) buf.write(child.text);
          }
          return store(buf.toString().trim());
        },
        'data': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          final els = _singleElements(node);
          if (els.isEmpty) return store('');
          return store(els.first.text);
        },
        'html': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.innerHtml);
          if (node is dom.Document) return store(node.outerHtml);
          if (node is dom.DocumentFragment) return store(node.outerHtml);
          if (node is List) {
            return store(node.whereType<dom.Element>().map((e) => e.innerHtml).join('\n'));
          }
          return store('');
        },
        'outer_html': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Element) return store(node.outerHtml);
          if (node is dom.Document) return store(node.outerHtml);
          if (node is dom.DocumentFragment) return store(node.outerHtml);
          if (node is List) {
            return store(node.whereType<dom.Element>().map((e) => e.outerHtml).join('\n'));
          }
          return store('');
        },
        'tag_name': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          return store(els.isNotEmpty ? (els.first.localName ?? '') : '');
        },
        'base_uri': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          return store(_getBaseUri(node));
        },
        'id': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          return store(els.isNotEmpty ? els.first.id : '');
        },
        'class_name': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          return store(els.isNotEmpty ? els.first.className : '');
        },
        'has_class': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final cls = readStr(_asInt(args[1]), _asInt(args[2]));
          return els.any((e) => e.classes.contains(cls)) ? 1 : 0;
        },
        'has_attr': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final attrName = readStr(_asInt(args[1]), _asInt(args[2]));
          final checkName = attrName.startsWith('abs:') ? attrName.substring(4) : attrName;
          return els.any((e) => e.attributes.containsKey(checkName)) ? 1 : 0;
        },
        'first': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List && node.isNotEmpty) return store(node.first);
          if (node is dom.Node) return store(node);
          return -5;
        },
        'last': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List && node.isNotEmpty) return store(node.last);
          if (node is dom.Node) return store(node);
          return -5;
        },
        'next': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          if (els.isNotEmpty && els.first.nextElementSibling != null) {
            return store(els.first.nextElementSibling);
          }
          return -5;
        },
        'previous': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          if (els.isNotEmpty && els.first.previousElementSibling != null) {
            return store(els.first.previousElementSibling);
          }
          return -5;
        },
        'parent': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Node && node.parent != null) return store(node.parent);
          return -5;
        },
        'children': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final out = <dom.Element>[];
          for (final e in els) {
            out.addAll(e.children);
          }
          return store(out);
        },
        'child_nodes': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final out = <dom.Node>[];
          for (final e in els) {
            out.addAll(e.nodes);
          }
          return store(out);
        },
        'siblings': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          if (els.isEmpty || els.first.parent == null) return store(<dom.Element>[]);
          return store(
            els.first.parent!.children.where((c) => c != els.first).toList(),
          );
        },
        'array': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is List) return store(List<dynamic>.from(node));
          if (node is dom.Node) return store(<dynamic>[node]);
          return store(<dynamic>[]);
        },
        'set_text': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final text = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            e.text = text;
          }
          return 0;
        },
        'set_html': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final html = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            e.innerHtml = html;
          }
          return 0;
        },
        'prepend': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final html = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            final frag = html_parser.parseFragment(html);
            for (var i = frag.nodes.length - 1; i >= 0; i--) {
              e.nodes.insert(0, frag.nodes[i]);
            }
          }
          return 0;
        },
        'append': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final html = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            final frag = html_parser.parseFragment(html);
            e.nodes.addAll(frag.nodes);
          }
          return 0;
        },
        'set_attr': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final k = readStr(_asInt(args[1]), _asInt(args[2]));
          final v = readStr(_asInt(args[3]), _asInt(args[4]));
          for (final e in els) {
            e.attributes[k] = v;
          }
          return 0;
        },
        'remove_attr': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final k = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            e.attributes.remove(k);
          }
          return 0;
        },
        'add_class': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final cls = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            e.classes.add(cls);
          }
          return 0;
        },
        'remove_class': (List<Object?> args) {
          final els = _singleElements(get(_asInt(args[0])));
          final cls = readStr(_asInt(args[1]), _asInt(args[2]));
          for (final e in els) {
            e.classes.remove(cls);
          }
          return 0;
        },
        'remove': (List<Object?> args) {
          final node = get(_asInt(args[0]));
          if (node is dom.Node) {
            node.remove();
          } else if (node is List) {
            for (final item in node) {
              if (item is dom.Node) item.remove();
            }
          }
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
          if (val == null) return -1;
          if (val is String && val.contains(':')) {
            final sep = val.indexOf(':');
            final kind = int.tryParse(val.substring(0, sep));
            if (kind != null) {
              try {
                final bytes = Uint8List.fromList(base64Decode(val.substring(sep + 1)));
                return store(bytes);
              } catch (_) {}
            }
          }
          return store(val);
        },
        'set': (List<Object?> args) {
          final key = readStr(_asInt(args[0]), _asInt(args[1]));
          final setter = defaultsSetHandler;
          if (args.length >= 4) {
            final kind = _asInt(args[2]);
            final valPtr = _asInt(args[3]);
            if (kind == 6) {
              if (setter != null) {
                setter(key, null);
              } else {
                KvStore.remove('aidoku_pref_${sourceId}_$key');
              }
              return 0;
            }
            final bytes = _readEncodedBuffer(valPtr);
            final encoded = '$kind:${base64Encode(bytes)}';
            if (setter != null) {
              setter(key, encoded);
            } else {
              setVal('aidoku_pref_${sourceId}_$key', encoded);
            }
            return 0;
          }
          final value = get(_asInt(args[2]));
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
