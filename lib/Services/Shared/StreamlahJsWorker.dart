import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_qjs/flutter_qjs.dart';

import '../../Logger.dart';
import '../Nuvio/Bridges/CryptoBridge.dart';
import '../Nuvio/Bridges/DomBridge.dart';
import '../Nuvio/Bridges/FetchBridge.dart';
import 'HlsAudioFixer.dart';
import 'QuickJsBytecodeCache.dart';

class StreamlahJsResult {
  final dynamic value;
  final Map<String, String?> prefs;
  final Map<String, dynamic>? state;

  StreamlahJsResult({
    this.value,
    this.prefs = const {},
    this.state,
  });
}

class StreamlahJsWorker {
  static final Map<String, String> _assetCache = {};

  static Future<String> loadAsset(String fileName) async {
    final cached = _assetCache[fileName];
    if (cached != null) return cached;
    String content = '';
    try {
      content = await rootBundle.loadString(
        'packages/anymex_extension_runtime_bridge/assets/js/$fileName',
      );
    } catch (_) {
      try {
        content = await rootBundle.loadString('assets/js/$fileName');
      } catch (_) {}
    }
    if (content.isNotEmpty) {
      _assetCache[fileName] = content;
    }
    return content;
  }

  static Future<StreamlahJsResult> run({
    required String label,
    required List<Map<String, String>> scripts,
    required String callJs,
    Duration timeout = const Duration(seconds: 45),
    bool recordHls = false,
  }) async {
    final hostPort = ReceivePort();
    Isolate? isolate;
    final completer = Completer<StreamlahJsResult>();

    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('$label timed out after ${timeout.inSeconds}s'));
      }
      isolate?.kill(priority: Isolate.immediate);
    });

    SendPort? workerPort;
    hostPort.listen((message) async {
      if (message is SendPort) {
        workerPort = message;
        return;
      }
      if (message is! Map) return;
      final kind = message['kind']?.toString();
      switch (kind) {
        case 'fetch':
          final id = message['id'] as int;
          try {
            final res = await FetchBridge.executeFetch(
              message['url']?.toString() ?? '',
              message['method']?.toString() ?? 'GET',
              message['headersJson']?.toString() ?? '{}',
              message['bodyKind']?.toString() ?? 'none',
              message['bodyValue']?.toString() ?? '',
              message['followRedirects'] != false,
              redirectMode: message['redirectMode']?.toString() ?? 'follow',
              timeoutMs: (message['timeoutMs'] as num?)?.toInt(),
              asBase64: message['asBase64'] == true,
            );
            if (recordHls) {
              try {
                final decoded = jsonDecode(res);
                if (decoded is Map && decoded['body'] is String) {
                  HlsAudioFixer.recordPlaylist(
                    decoded['finalUrl']?.toString() ??
                        message['url']?.toString() ??
                        '',
                    decoded['body'] as String,
                  );
                }
              } catch (_) {}
            }
            workerPort?.send({'kind': 'reply', 'id': id, 'data': res});
          } catch (e) {
            workerPort?.send({
              'kind': 'reply',
              'id': id,
              'data': jsonEncode({
                'ok': false,
                'status': 0,
                'statusText': e.toString(),
                'url': message['url']?.toString() ?? '',
                'finalUrl': message['url']?.toString() ?? '',
                'headers': <String, String>{},
                'setCookie': <String>[],
                'body': '',
                'bodyBase64': '',
                '__networkError': e.toString(),
              }),
            });
          }
          break;
        case 'log':
          Logger.log('[$label] ${message['message'] ?? ''}');
          break;
        case 'done':
          if (!completer.isCompleted) {
            final rawPrefs = message['prefs'];
            final prefs = <String, String?>{};
            if (rawPrefs is Map) {
              rawPrefs.forEach((k, v) {
                prefs[k.toString()] = v?.toString();
              });
            }
            final rawState = message['state'];
            final state = rawState is Map
                ? Map<String, dynamic>.from(rawState)
                : null;
            completer.complete(StreamlahJsResult(
              value: message['value'],
              prefs: prefs,
              state: state,
            ));
          }
          break;
        case 'error':
          if (!completer.isCompleted) {
            completer.completeError(
              Exception(message['error']?.toString() ?? 'Unknown JS error'),
            );
          }
          break;
      }
    });

    try {
      isolate = await Isolate.spawn(
        _streamlahWorkerMain,
        {
          'sendPort': hostPort.sendPort,
          'scripts': scripts,
          'callJs': callJs,
        },
        debugName: label,
      );
      return await completer.future;
    } finally {
      timer.cancel();
      isolate?.kill(priority: Isolate.immediate);
      hostPort.close();
    }
  }
}

const String _bootstrapJs = '''
(function(G) {
  if (!G.global) G.global = G;
  if (!G.window) G.window = G;
  if (!G.self) G.self = G;
  G.__nuvio_seq = 0;
  G.__nuvio_pending = {};
  G.__nuvio_settle = function(id, payload, error) {
    var p = G.__nuvio_pending[id];
    if (!p) return;
    delete G.__nuvio_pending[id];
    if (error != null) p.reject(new Error(String(error)));
    else p.resolve(payload);
  };
  var origSend = G.sendMessage;
  G.__sleep = function(ms) {
    return new Promise(function(resolve) {
      var id = 't' + (++G.__nuvio_seq);
      G.__nuvio_pending[id] = { resolve: resolve, reject: resolve };
      origSend('__sleep', JSON.stringify({ id: id, ms: Math.max(0, Number(ms) || 0) }));
    });
  };
  G.setTimeout = function(fn, ms) {
    var args = Array.prototype.slice.call(arguments, 2);
    var id = 'st' + (++G.__nuvio_seq);
    G.__timers = G.__timers || {};
    G.__timers[id] = true;
    G.__sleep(ms).then(function() {
      if (!G.__timers || !G.__timers[id]) return;
      delete G.__timers[id];
      if (typeof fn === 'function') fn.apply(null, args);
    });
    return id;
  };
  G.clearTimeout = function(id) {
    if (G.__timers) delete G.__timers[id];
  };
  if (!G.AbortController) {
    G.AbortController = function() {
      this.signal = { aborted: false, addEventListener: function() {}, removeEventListener: function() {} };
      this.abort = function() { this.signal.aborted = true; };
    };
  }
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function toB64(bytes) {
    var s = '';
    for (var i = 0; i < bytes.length; i += 3) {
      var n = (bytes[i] << 16) | (i + 1 < bytes.length ? bytes[i + 1] << 8 : 0) | (i + 2 < bytes.length ? bytes[i + 2] : 0);
      s += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + (i + 1 < bytes.length ? B64[(n >> 6) & 63] : '=') + (i + 2 < bytes.length ? B64[n & 63] : '=');
    }
    return s;
  }
  function fromB64(str) {
    var s = String(str || '').replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/]/g, '');
    var out = [], bits = 0, n = 0;
    for (var i = 0; i < s.length; i++) {
      var idx = B64.indexOf(s[i]);
      if (idx < 0) continue;
      n = (n << 6) | idx;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((n >> bits) & 255);
      }
    }
    return new Uint8Array(out);
  }
  if (!G.btoa) {
    G.btoa = function(str) {
      var bytes = [];
      for (var i = 0; i < str.length; i++) bytes.push(str.charCodeAt(i) & 255);
      return toB64(bytes);
    };
  }
  if (!G.atob) {
    G.atob = function(b64) {
      var bytes = fromB64(b64);
      var parts = [];
      for (var i = 0; i < bytes.length; i += 8192) {
        parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + 8192)));
      }
      return parts.join('');
    };
  }
  if (!G.crypto) G.crypto = {};
  if (!G.crypto.getRandomValues) {
    G.crypto.getRandomValues = function(arr) {
      var hex = origSend('nuvio_crypto', JSON.stringify({ op: 'random', bytes: arr.length }));
      for (var i = 0; i < arr.length; i++) {
        arr[i] = parseInt(hex.substr(i * 2, 2), 16) || 0;
      }
      return arr;
    };
  }
  if (!G.URLSearchParams) {
    G.URLSearchParams = function(init) {
      this._pairs = [];
      if (typeof init === 'string') {
        var s = init.charAt(0) === '?' ? init.slice(1) : init;
        if (s) {
          var parts = s.split('&');
          for (var i = 0; i < parts.length; i++) {
            var eq = parts[i].indexOf('=');
            if (eq < 0) this._pairs.push([decodeURIComponent(parts[i].replace(/\\+/g, ' ')), '']);
            else this._pairs.push([decodeURIComponent(parts[i].slice(0, eq).replace(/\\+/g, ' ')), decodeURIComponent(parts[i].slice(eq + 1).replace(/\\+/g, ' '))]);
          }
        }
      } else if (init && typeof init === 'object') {
        var keys = Object.keys(init);
        for (var j = 0; j < keys.length; j++) this._pairs.push([keys[j], String(init[keys[j]])]);
      }
    };
    G.URLSearchParams.prototype.append = function(k, v) { this._pairs.push([String(k), String(v)]); };
    G.URLSearchParams.prototype.set = function(k, v) {
      k = String(k); v = String(v);
      this._pairs = this._pairs.filter(function(p) { return p[0] !== k; });
      this._pairs.push([k, v]);
    };
    G.URLSearchParams.prototype.get = function(k) {
      for (var i = 0; i < this._pairs.length; i++) if (this._pairs[i][0] === k) return this._pairs[i][1];
      return null;
    };
    G.URLSearchParams.prototype.toString = function() {
      return this._pairs.map(function(p) { return encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1]); }).join('&');
    };
  }
  function makeHeaders(raw) {
    var map = {};
    if (raw && typeof raw === 'object') {
      Object.keys(raw).forEach(function(k) { map[k.toLowerCase()] = String(raw[k]); });
    }
    return {
      get: function(k) { return map[String(k).toLowerCase()] || null; },
      has: function(k) { return Object.prototype.hasOwnProperty.call(map, String(k).toLowerCase()); },
      forEach: function(cb) { Object.keys(map).forEach(function(k) { cb(map[k], k); }); },
      entries: function() { return Object.keys(map).map(function(k) { return [k, map[k]]; }); }
    };
  }
  G.fetch = function(input, init) {
    init = init || {};
    var url = typeof input === 'string' ? input : String(input && input.url || input);
    var headers = {};
    if (init.headers) {
      if (typeof init.headers.forEach === 'function' && !Array.isArray(init.headers)) {
        init.headers.forEach(function(v, k) { headers[k] = String(v); });
      } else if (Array.isArray(init.headers)) {
        init.headers.forEach(function(p) { headers[p[0]] = String(p[1]); });
      } else {
        Object.keys(init.headers).forEach(function(k) { headers[k] = String(init.headers[k]); });
      }
    }
    var bodyKind = 'none', bodyValue = '';
    if (init.body != null) {
      if (typeof Uint8Array !== 'undefined' && init.body instanceof Uint8Array) {
        bodyKind = 'base64';
        bodyValue = toB64(init.body);
      } else if (typeof ArrayBuffer !== 'undefined' && init.body instanceof ArrayBuffer) {
        bodyKind = 'base64';
        bodyValue = toB64(new Uint8Array(init.body));
      } else {
        bodyKind = 'text';
        bodyValue = String(init.body);
      }
    }
    var id = 'f' + (++G.__nuvio_seq);
    return new Promise(function(resolve) {
      G.__nuvio_pending[id] = {
        resolve: function(raw) {
          var o;
          try { o = JSON.parse(raw); } catch (e) { o = { ok: false, status: 0, statusText: String(e), headers: {}, body: '', __networkError: String(e) }; }
          var bodyText = o.body || '';
          var b64 = o.bodyBase64 || '';
          resolve({
            ok: !!o.ok,
            status: o.status || 0,
            statusText: o.statusText || '',
            url: o.finalUrl || o.url || url,
            redirected: !!(o.finalUrl && o.finalUrl !== url),
            headers: makeHeaders(o.headers || {}),
            _body: bodyText,
            _base64: b64,
            _networkError: o.__networkError || null,
            text: function() { return Promise.resolve(bodyText); },
            json: function() { return Promise.resolve(JSON.parse(bodyText)); },
            arrayBuffer: function() {
              if (b64) return Promise.resolve(fromB64(b64).buffer);
              var arr = new Uint8Array(bodyText.length);
              for (var i = 0; i < bodyText.length; i++) arr[i] = bodyText.charCodeAt(i) & 255;
              return Promise.resolve(arr.buffer);
            }
          });
        },
        reject: function(err) {
          resolve({ ok: false, status: 0, statusText: String(err), url: url, headers: makeHeaders({}), _body: '', _base64: '', _networkError: String(err) });
        }
      };
      origSend('nuvio_fetch', JSON.stringify({
        id: id,
        url: url,
        method: String(init.method || 'GET').toUpperCase(),
        headers: headers,
        bodyKind: bodyKind,
        bodyValue: bodyValue,
        follow: init.redirect !== 'manual',
        redirectMode: init.redirect || 'follow',
        timeoutMs: init.timeoutMs || null,
        asBase64: init.as === 'base64' || init.responseType === 'arraybuffer'
      }));
    });
  };
  if (!G.CryptoJS) {
    function wordToHex(w) {
      if (!w || !w.words) return '';
      var bytes = [];
      for (var i = 0; i < (w.sigBytes || 0); i++) {
        bytes.push((w.words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff);
      }
      var s = '';
      for (var j = 0; j < bytes.length; j++) s += (bytes[j] < 16 ? '0' : '') + bytes[j].toString(16);
      return s;
    }
    function utf8ToHex(str) {
      var s = unescape(encodeURIComponent(String(str)));
      var out = '';
      for (var i = 0; i < s.length; i++) out += (s.charCodeAt(i) < 16 ? '0' : '') + s.charCodeAt(i).toString(16);
      return out;
    }
    function makeAlg(alg) {
      return function(data) {
        var hex = typeof data === 'string' ? utf8ToHex(data) : wordToHex(data);
        var res = origSend('nuvio_crypto', JSON.stringify({ op: 'digest', alg: alg, data: hex }));
        return { toString: function() { return res; } };
      };
    }
    G.CryptoJS = {
      MD5: makeAlg('MD5'),
      SHA1: makeAlg('SHA1'),
      SHA256: makeAlg('SHA256'),
      SHA384: makeAlg('SHA384'),
      SHA512: makeAlg('SHA512'),
      enc: {
        Hex: { stringify: function(x) { return typeof x === 'string' ? x : wordToHex(x); } },
        Base64: { stringify: function(x) { return toB64(typeof x === 'string' ? fromB64(x) : new Uint8Array()); } }
      }
    };
  }
  G.console = G.console || {};
  ['log', 'info', 'warn', 'error', 'debug'].forEach(function(level) {
    G.console[level] = function() {
      var msg = Array.prototype.slice.call(arguments).map(function(a) {
        try { return typeof a === 'object' && a !== null ? JSON.stringify(a) : String(a); } catch (_) { return String(a); }
      }).join(' ');
      try { origSend('nuvio_log', '[' + level + '] ' + msg); } catch (_) {}
    };
  });
})(globalThis);
''';

Future<void> _streamlahWorkerMain(Map<String, dynamic> init) async {
  final SendPort hostSendPort = init['sendPort'] as SendPort;
  final List<Map<String, String>> scripts = (init['scripts'] as List)
      .map((e) => Map<String, String>.from(e as Map))
      .toList();
  final String callJs = init['callJs'] as String;

  final workerPort = ReceivePort();
  hostSendPort.send(workerPort.sendPort);

  final dom = DomBridge();
  final pendingReplies = <int, Completer<String>>{};
  final prefs = <String, String?>{};
  int nextId = 1;
  bool finished = false;

  QuickJsRuntime2? runtime;
  Timer? pumpTimer;

  void settle(String id, String? payload, String? error) {
    if (finished || runtime == null) return;
    final pJson = payload != null ? jsonEncode(payload) : 'null';
    final eJson = error != null ? jsonEncode(error) : 'null';
    runtime.evaluate('globalThis.__nuvio_settle(${jsonEncode(id)}, $pJson, $eJson);');
    runtime.executePendingJob();
  }

  void finishDone(dynamic value, Map<String, dynamic>? state) {
    if (finished) return;
    finished = true;
    hostSendPort.send({
      'kind': 'done',
      'value': value,
      'prefs': prefs,
      'state': state,
    });
  }

  void finishError(String error) {
    if (finished) return;
    finished = true;
    hostSendPort.send({'kind': 'error', 'error': error});
  }

  workerPort.listen((message) {
    if (message is! Map) return;
    if (message['kind'] == 'reply') {
      final id = message['id'] as int;
      pendingReplies.remove(id)?.complete(message['data']?.toString() ?? '');
    }
  });

  try {
    runtime = QuickJsRuntime2(stackSize: 4 * 1024 * 1024);
    runtime.enableHandlePromises();

    runtime.onMessage('nuvio_fetch', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final reqId = args['id']?.toString() ?? '';
        final replyId = nextId++;
        final completer = Completer<String>();
        pendingReplies[replyId] = completer;
        hostSendPort.send({
          'kind': 'fetch',
          'id': replyId,
          'url': args['url']?.toString() ?? '',
          'method': args['method']?.toString() ?? 'GET',
          'headersJson': jsonEncode(args['headers'] ?? {}),
          'bodyKind': args['bodyKind']?.toString() ?? 'none',
          'bodyValue': args['bodyValue']?.toString() ?? '',
          'followRedirects': args['follow'] != false,
          'redirectMode': args['redirectMode']?.toString() ?? 'follow',
          'timeoutMs': (args['timeoutMs'] as num?)?.toInt(),
          'asBase64': args['asBase64'] == true,
        });
        completer.future.then((res) => settle(reqId, res, null));
      } catch (e) {
        final reqId = (raw is Map ? raw['id'] : null)?.toString() ?? '';
        if (reqId.isNotEmpty) settle(reqId, null, e.toString());
      }
      return '';
    });

    runtime.onMessage('__sleep', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final reqId = args['id']?.toString() ?? '';
        final ms = ((args['ms'] as num?)?.toInt() ?? 0).clamp(0, 60000);
        Future.delayed(Duration(milliseconds: ms), () {
          settle(reqId, '', null);
        });
      } catch (_) {}
      return '';
    });

    runtime.onMessage('nuvio_log', (dynamic raw) {
      hostSendPort.send({'kind': 'log', 'message': raw?.toString() ?? ''});
      return '';
    });

    runtime.onMessage('nuvio_crypto', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final op = args['op']?.toString() ?? '';
        switch (op) {
          case 'digest':
            return CryptoBridge.digest(
              args['alg']?.toString() ?? 'SHA256',
              args['data']?.toString() ?? '',
            );
          case 'hmac':
            return CryptoBridge.hmac(
              args['alg']?.toString() ?? 'SHA256',
              args['key']?.toString() ?? '',
              args['data']?.toString() ?? '',
            );
          case 'aes_encrypt':
            return CryptoBridge.aesEncrypt(
              args['mode']?.toString() ?? 'CBC',
              args['key']?.toString() ?? '',
              args['iv']?.toString() ?? '',
              args['data']?.toString() ?? '',
            );
          case 'aes_decrypt':
            return CryptoBridge.aesDecrypt(
              args['mode']?.toString() ?? 'CBC',
              args['key']?.toString() ?? '',
              args['iv']?.toString() ?? '',
              args['data']?.toString() ?? '',
            );
          case 'pbkdf2':
            return CryptoBridge.pbkdf2(
              args['pass']?.toString() ?? '',
              args['salt']?.toString() ?? '',
              (args['iterations'] as num?)?.toInt() ?? 1000,
              (args['bits'] as num?)?.toInt() ?? 256,
              args['alg']?.toString() ?? 'SHA256',
            );
          case 'random':
            return CryptoBridge.getRandomValues((args['bytes'] as num?)?.toInt() ?? 16);
          default:
            return '__NUVIO_ERR__Unsupported op: $op';
        }
      } catch (e) {
        return '__NUVIO_ERR__$e';
      }
    });

    runtime.onMessage('nuvio_dom_load', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        return dom.load(
          args['html']?.toString() ?? '',
          baseUrl: args['base']?.toString() ?? '',
        );
      } catch (e) {
        return '!$e';
      }
    });

    runtime.onMessage('nuvio_dom_y', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        return dom.jsoupOp(
          args['doc']?.toString() ?? '',
          args['node']?.toString() ?? '',
          args['fn']?.toString() ?? '',
          args['arg']?.toString() ?? '',
        );
      } catch (e) {
        return '!$e';
      }
    });

    runtime.onMessage('sky_pref', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final k = args['key']?.toString() ?? '';
        if (k.isNotEmpty) {
          prefs[k] = args['value']?.toString();
        }
      } catch (_) {}
      return '';
    });

    runtime.onMessage('sky_ask', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final reqId = args['id']?.toString() ?? '';
        if (reqId.isNotEmpty) {
          Future.microtask(() => settle(reqId, null, 'Unsupported host request'));
        }
      } catch (_) {}
      return '';
    });

    runtime.onMessage('nuvio_cf_solve', (dynamic raw) {
      try {
        final args = raw is String ? jsonDecode(raw) as Map : raw as Map;
        final reqId = args['id']?.toString() ?? '';
        if (reqId.isNotEmpty) {
          Future.microtask(() => settle(reqId, null, 'Cloudflare check not cleared'));
        }
      } catch (_) {}
      return '';
    });

    runtime.onMessage('sky_result', (dynamic raw) {
      try {
        final decoded = raw is String ? jsonDecode(raw) as Map : raw as Map;
        if (decoded['error'] != null) {
          finishError(decoded['error'].toString());
        } else {
          final rawState = decoded['state'];
          finishDone(
            decoded['value'],
            rawState is Map ? Map<String, dynamic>.from(rawState) : null,
          );
        }
      } catch (e) {
        finishError(e.toString());
      }
      return '';
    });

    QuickJsBytecodeCache.evalScript(runtime, '__bootstrap__', _bootstrapJs, fileName: 'bootstrap.js');
    for (final s in scripts) {
      final key = s['key'] ?? '';
      final code = s['code'] ?? '';
      final name = s['name'] ?? 'script.js';
      if (code.isEmpty) continue;
      if (key.isNotEmpty) {
        QuickJsBytecodeCache.evalScript(runtime, key, code, fileName: name);
      } else {
        final res = runtime.evaluate(code, name: name);
        if (res.isError) {
          throw StateError('JS eval error in $name: ${res.stringResult}');
        }
      }
    }

    final callRes = runtime.evaluate(callJs, name: 'call.js');
    if (callRes.isError) {
      finishError(callRes.stringResult);
      return;
    }

    pumpTimer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (!finished) {
        runtime?.executePendingJob();
      }
    });

    while (!finished) {
      runtime.executePendingJob();
      await Future.delayed(const Duration(milliseconds: 10));
    }
  } catch (e) {
    finishError(e.toString());
  } finally {
    pumpTimer?.cancel();
    dom.clear();
    try {
      runtime?.dispose();
    } catch (_) {}
    workerPort.close();
  }
}
