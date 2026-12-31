import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:flutter_qjs/flutter_qjs.dart';
import '../../Logger.dart';
import '../Nuvio/Bridges/CryptoBridge.dart';
import '../Nuvio/Bridges/DomBridge.dart';
import '../Nuvio/Bridges/FetchBridge.dart';
import '../Nuvio/NuvioJsPolyfills.dart';

class SeanimeJsRuntime {
  static String _parseUrl(String url, String base) {
    try {
      final uri =
          base.isNotEmpty ? Uri.parse(base).resolve(url) : Uri.parse(url);
      return jsonEncode({
        'href': uri.toString(),
        'protocol': uri.scheme.isNotEmpty ? '${uri.scheme}:' : '',
        'host': uri.host + (uri.hasPort ? ':${uri.port}' : ''),
        'hostname': uri.host,
        'port': uri.hasPort ? uri.port.toString() : '',
        'pathname': uri.path.isNotEmpty ? uri.path : '/',
        'search': uri.hasQuery ? '?${uri.query}' : '',
        'hash': uri.hasFragment ? '#${uri.fragment}' : '',
        'origin': uri.origin,
      });
    } catch (_) {
      return jsonEncode({
        'href': url,
        'protocol': '',
        'host': '',
        'hostname': '',
        'port': '',
        'pathname': '',
        'search': '',
        'hash': '',
        'origin': '',
      });
    }
  }

  static void _freeJs(dynamic ref) {
    if (ref == null) return;
    try {
      ref.free();
    } catch (_) {
      try {
        ref.destroy();
      } catch (_) {}
    }
  }

  static bool _isStatementStart(String s, int idx) {
    var k = idx - 1;
    while (k >= 0 && (s[k] == ' ' || s[k] == '\t')) {
      k--;
    }
    if (k < 0) return true;
    final prev = s[k];
    return prev == '\n' || prev == '\r' || prev == ';' || prev == '{' || prev == '}';
  }

  static int _skipBalanced(String s, int idx, String open, String close) {
    var depth = 0;
    var j = idx;
    final len = s.length;
    while (j < len) {
      final c = s[j];
      if (c == '"' || c == "'" || c == '`') {
        final q = c;
        j++;
        while (j < len) {
          if (s[j] == '\\') {
            j += 2;
            continue;
          }
          if (s[j] == q) {
            j++;
            break;
          }
          j++;
        }
        continue;
      }
      if (c == open) depth++;
      if (c == close) {
        depth--;
        if (depth <= 0) return j + 1;
      }
      j++;
    }
    return len;
  }

  static int _skipTypeExpr(String s, int idx, {bool stopOnBodyBrace = false}) {
    var j = idx;
    final len = s.length;
    while (j < len && (s[j] == ' ' || s[j] == '\t')) {
      j++;
    }
    final typeStart = j;
    var angle = 0;
    var paren = 0;
    var brace = 0;
    var bracket = 0;
    while (j < len) {
      final c = s[j];
      if (c == '"' || c == "'" || c == '`') {
        final q = c;
        j++;
        while (j < len) {
          if (s[j] == '\\') {
            j += 2;
            continue;
          }
          if (s[j] == q) {
            j++;
            break;
          }
          j++;
        }
        continue;
      }
      if (c == '<') {
        angle++;
      } else if (c == '>') {
        if (angle > 0) {
          angle--;
        } else if (paren == 0 && brace == 0 && bracket == 0) {
          break;
        }
      } else if (c == '(') {
        paren++;
      } else if (c == ')') {
        if (paren > 0) {
          paren--;
        } else if (angle == 0 && brace == 0 && bracket == 0) {
          break;
        }
      } else if (c == '{') {
        if (stopOnBodyBrace && angle == 0 && paren == 0 && brace == 0 && bracket == 0 && j > typeStart) {
          break;
        }
        brace++;
      } else if (c == '}') {
        if (brace > 0) {
          brace--;
        } else if (angle == 0 && paren == 0 && bracket == 0) {
          break;
        }
      } else if (c == '[') {
        bracket++;
      } else if (c == ']') {
        if (bracket > 0) {
          bracket--;
        } else if (angle == 0 && paren == 0 && brace == 0) {
          break;
        }
      } else if (angle == 0 && paren == 0 && brace == 0 && bracket == 0) {
        if (c == '=' && j + 1 < len && s[j + 1] == '>') {
          if (stopOnBodyBrace) {
            break;
          }
          j += 2;
          continue;
        }
        if (c == ',' || c == '=' || c == ';' || c == '\n') {
          break;
        }
      }
      j++;
    }
    return j;
  }

  static String stripTypeScript(String code) => _stripTypeScript(code);

  static String _stripTypeScript(String code) {
    var out = code;
    out = out.replaceAll(RegExp(r'///\s*<reference[^>]*/>\s*'), '');
    out = out.replaceAll(
        RegExp(r'^\s*import\s+type\s+.*?;?\s*$', multiLine: true), '');
    out = out.replaceAll(
        RegExp(r'^\s*export\s+type\s+\w+.*?;\s*$', multiLine: true), '');
    out = out.replaceAll(
        RegExp(r'\bexport\s+(?=class|function|const|let|var|async|interface|type|enum)'),
        '');
    out = out.replaceAll(RegExp(r'\bexport\s+default\s+'), '');
    out = out.replaceAllMapped(
      RegExp(r'\b(private|public|protected|readonly|override)\s+(?=[A-Za-z_$])'),
      (_) => '',
    );

    final buf = StringBuffer();
    var i = 0;
    final len = out.length;

    while (i < len) {
      final ch = out[i];

      if (ch == '"' || ch == "'" || ch == '`') {
        final quote = ch;
        buf.write(ch);
        i++;
        while (i < len) {
          final c = out[i];
          buf.write(c);
          if (c == '\\' && i + 1 < len) {
            i++;
            buf.write(out[i]);
            i++;
            continue;
          }
          if (c == quote) {
            i++;
            break;
          }
          i++;
        }
        continue;
      }

      if (ch == '/' && i + 1 < len && out[i + 1] == '/') {
        while (i < len && out[i] != '\n') {
          buf.write(out[i]);
          i++;
        }
        continue;
      }

      if (ch == '/' && i + 1 < len && out[i + 1] == '*') {
        buf.write('/*');
        i += 2;
        while (i < len) {
          if (out[i] == '*' && i + 1 < len && out[i + 1] == '/') {
            buf.write('*/');
            i += 2;
            break;
          }
          buf.write(out[i]);
          i++;
        }
        continue;
      }

      if (ch == '/') {
        var pk = i - 1;
        while (pk >= 0 && (out[pk] == ' ' || out[pk] == '\t')) {
          pk--;
        }
        final isRegex = pk < 0 ||
            '=(,:![!&|?{};\n\r'.contains(out[pk]) ||
            (pk >= 5 && out.substring(pk - 5, pk + 1) == 'return');
        if (isRegex) {
          buf.write('/');
          i++;
          var inClass = false;
          while (i < len) {
            final c = out[i];
            buf.write(c);
            if (c == '\\' && i + 1 < len) {
              i++;
              buf.write(out[i]);
              i++;
              continue;
            }
            if (c == '[') inClass = true;
            if (c == ']') inClass = false;
            if (c == '/' && !inClass) {
              i++;
              break;
            }
            if (c == '\n') {
              i++;
              break;
            }
            i++;
          }
          continue;
        }
      }

      if (_isStatementStart(out, i) && out.startsWith('declare ', i)) {
        final braceIdx = out.indexOf('{', i);
        final semiIdx = out.indexOf(';', i);
        final nlIdx = out.indexOf('\n', i);
        if (braceIdx != -1 &&
            (semiIdx == -1 || braceIdx < semiIdx) &&
            (nlIdx == -1 || braceIdx < nlIdx)) {
          i = _skipBalanced(out, braceIdx, '{', '}');
          continue;
        } else {
          var j = i;
          while (j < len && out[j] != ';' && out[j] != '\n') {
            j++;
          }
          if (j < len) j++;
          i = j;
          continue;
        }
      }

      if (_isStatementStart(out, i) && out.startsWith('interface ', i)) {
        final braceIdx = out.indexOf('{', i);
        if (braceIdx != -1) {
          i = _skipBalanced(out, braceIdx, '{', '}');
          continue;
        }
      }

      if (_isStatementStart(out, i) && out.startsWith('type ', i)) {
        final eqIdx = out.indexOf('=', i);
        final nlIdx = out.indexOf('\n', i);
        if (eqIdx != -1 && (nlIdx == -1 || eqIdx < nlIdx)) {
          var j = eqIdx + 1;
          var braceDepth = 0;
          var parenDepth = 0;
          while (j < len) {
            final c = out[j];
            if (c == '{') braceDepth++;
            if (c == '}') braceDepth--;
            if (c == '(') parenDepth++;
            if (c == ')') parenDepth--;
            if (braceDepth == 0 && parenDepth == 0 && (c == ';' || c == '\n')) {
              j++;
              break;
            }
            j++;
          }
          i = j;
          continue;
        }
      }

      if (_isStatementStart(out, i) &&
          (out.startsWith('const ', i) ||
              out.startsWith('let ', i) ||
              out.startsWith('var ', i))) {
        final kwEnd = out.indexOf(' ', i) + 1;
        buf.write(out.substring(i, kwEnd));
        i = kwEnd;
        while (i < len && (out[i] == ' ' || out[i] == '\t')) {
          buf.write(out[i]);
          i++;
        }
        if (i < len && (out[i] == '{' || out[i] == '[')) {
          final close = out[i] == '{' ? '}' : ']';
          final endPat = _skipBalanced(out, i, out[i], close);
          buf.write(out.substring(i, endPat));
          i = endPat;
        } else {
          while (i < len && RegExp(r'[A-Za-z0-9_$]').hasMatch(out[i])) {
            buf.write(out[i]);
            i++;
          }
        }
        var k = i;
        while (k < len && (out[k] == ' ' || out[k] == '\t')) k++;
        if (k < len && out[k] == '!') k++;
        while (k < len && (out[k] == ' ' || out[k] == '\t')) k++;
        if (k < len && out[k] == ':') {
          i = _skipTypeExpr(out, k + 1);
        }
        continue;
      }

      if (_isStatementStart(out, i) &&
          RegExp(r'[A-Za-z_$]').hasMatch(ch) &&
          !out.startsWith('return ', i) &&
          !out.startsWith('case ', i) &&
          !out.startsWith('default:', i)) {
        var j = i;
        while (j < len && RegExp(r'[A-Za-z0-9_$]').hasMatch(out[j])) {
          j++;
        }
        var k = j;
        while (k < len && (out[k] == ' ' || out[k] == '\t')) k++;
        final hasBangOrQ = k < len && (out[k] == '!' || out[k] == '?');
        if (hasBangOrQ) k++;
        while (k < len && (out[k] == ' ' || out[k] == '\t')) k++;
        if (k < len && out[k] == ':') {
          final afterType = _skipTypeExpr(out, k + 1);
          var m = afterType;
          while (m < len && (out[m] == ' ' || out[m] == '\t')) m++;
          if (m < len &&
              out[m] == '=' &&
              (m + 1 >= len || (out[m + 1] != '=' && out[m + 1] != '>'))) {
            buf.write(out.substring(i, j));
            i = afterType;
            continue;
          }
        }
      }

      if (_isStatementStart(out, i) && out.startsWith('enum ', i)) {
        final nameStart = i + 5;
        final braceIdx = out.indexOf('{', nameStart);
        if (braceIdx != -1) {
          final enumName = out.substring(nameStart, braceIdx).trim();
          final endBrace = _skipBalanced(out, braceIdx, '{', '}');
          final body = out.substring(braceIdx + 1, endBrace - 1);
          final entries = <String>[];
          var autoVal = 0;
          for (final rawLine in body.split(',')) {
            final line = rawLine.trim();
            if (line.isEmpty) continue;
            final eq = line.indexOf('=');
            if (eq != -1) {
              final k = line.substring(0, eq).trim();
              final v = line.substring(eq + 1).trim();
              final numV = int.tryParse(v);
              if (numV != null) autoVal = numV + 1;
              entries.add('$k: $v');
            } else {
              entries.add('$line: ${autoVal++}');
            }
          }
          buf.write('const $enumName = { ${entries.join(', ')} };');
          i = endBrace;
          continue;
        }
      }

      if (ch == ')' && i + 1 < len) {
        buf.write(')');
        i++;
        var k = i;
        while (k < len && (out[k] == ' ' || out[k] == '\t')) {
          k++;
        }
        if (k < len && out[k] == ':') {
          var tEnd = _skipTypeExpr(out, k + 1, stopOnBodyBrace: true);
          while (tEnd < len && (out[tEnd] == ' ' || out[tEnd] == '\t')) {
            tEnd++;
          }
          if (tEnd < len &&
              (out[tEnd] == '{' ||
                  (out[tEnd] == '=' &&
                      tEnd + 1 < len &&
                      out[tEnd + 1] == '>'))) {
            buf.write(' ');
            i = tEnd;
          }
        }
        continue;
      }

      if (ch == '!' && i > 0 && (i + 1 >= len || out[i + 1] != '=')) {
        final prev = out[i - 1];
        if (prev == ')' ||
            prev == ']' ||
            RegExp(r'[A-Za-z0-9_$]').hasMatch(prev)) {
          i++;
          continue;
        }
      }

      if (ch == ' ' && out.startsWith(' as ', i)) {
        final tEnd = _skipTypeExpr(out, i + 4);
        i = tEnd;
        continue;
      }

      buf.write(ch);
      i++;
    }

    var res = buf.toString();

    final paramTypeRe = RegExp(
      r'([A-Za-z_$][\w$]*)\s*\??\s*:\s*(?:\([^)]*\)\s*=>\s*[A-Za-z_$][\w$]*(?:\[\])*|\{[^{}]*\}(?:\[\])*|\([^)]*\)(?:\[\])*|"[^"]*"|\x27[^\x27]*\x27|(?:string|number|boolean|any|void|unknown|never|object)(?:\[\])*|Record\s*<[^>]+>|Array\s*<[^>]+>|[A-Z][A-Za-z0-9_$]*(?:\[\])*(?:<[^>]+>)?)(?:\s*\|\s*(?:\{[^{}]*\}(?:\[\])*|\([^)]*\)(?:\[\])*|"[^"]*"|\x27[^\x27]*\x27|(?:string|number|boolean|null|undefined|any|void|object)(?:\[\])*|[A-Z][A-Za-z0-9_$]*(?:\[\])*(?:<[^>]+>)?))*(?=\s*(?:[,)=]|$))',
    );

    res = res.replaceAllMapped(
      RegExp(r'\(((?:[^()]|\([^()]*\))*)\)(?=\s*(?:\{|=>))'),
      (m) => '(${m.group(1)!.replaceAllMapped(paramTypeRe, (pm) => pm.group(1)!)})',
    );

    res = res.replaceAllMapped(
      RegExp(r'\bimplements\s+[A-Za-z_$][\w$]*(?:\s*,\s*[A-Za-z_$][\w$]*)*\s*(?=\{)'),
      (_) => '',
    );

    res = res.replaceAllMapped(
      RegExp(r'([A-Za-z_$][\w$]*)<[^<>\n]+>(?=\s*\()'),
      (m) => m.group(1)!,
    );

    return res;
  }

  static const String _seanimeShims = '''
globalThis.LoadDoc = function(html) {
  return globalThis.cheerio.load(html);
};
globalThis.Doc = function(html) {
  return globalThis.cheerio.load(html);
};
globalThis.\$isOffline = function() {
  return false;
};
globalThis.\$toString = function(v) {
  if (v === null || v === undefined) return '';
  return String(v);
};
globalThis.\$getUserPreference = function(key) {
  try {
    const prefs = JSON.parse(__get_user_prefs());
    return prefs[key];
  } catch (_) {
    return undefined;
  }
};
globalThis.\$store = {
  _data: {},
  get: function(key) { return this._data[key]; },
  set: function(key, val) { this._data[key] = val; },
  remove: function(key) { delete this._data[key]; },
  clear: function() { this._data = {}; }
};
''';

  static Future<dynamic> invokeMethod({
    required String sourceId,
    required String payload,
    required String methodName,
    List<dynamic> args = const [],
    Map<String, dynamic>? userPrefs,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final jsPayload = _stripTypeScript(payload);
    final fullScript = '''
${NuvioJsPolyfills.staticPolyfillCode}
$_seanimeShims
var module = { exports: {} };
var exports = module.exports;
$jsPayload
(async function() {
  try {
    var ProviderCtor = (typeof Provider === 'function')
      ? Provider
      : (globalThis.Provider || (module.exports && module.exports.Provider) || (typeof module.exports === 'function' ? module.exports : null));
    if (typeof ProviderCtor !== 'function') {
      __capture_result(JSON.stringify({ __error: 'Provider class not found' }));
      return;
    }
    var instance = new ProviderCtor();
    if (!instance || typeof instance['$methodName'] !== 'function') {
      __capture_result(JSON.stringify({ __error: 'Method $methodName not found on Provider' }));
      return;
    }
    var callArgs = JSON.parse(__get_call_args());
    var out = await instance['$methodName'].apply(instance, callArgs);
    __capture_result(JSON.stringify({ __ok: true, data: out === undefined ? null : out }));
  } catch (e) {
    __capture_result(JSON.stringify({ __error: (e && e.message ? e.message : String(e)) + (e && e.stack ? ' | ' + e.stack : '') }));
  }
})();
''';

    final hostPort = ReceivePort();
    final completer = Completer<dynamic>();
    SendPort? workerPort;
    Isolate? isolate;
    var done = false;

    final timer = Timer(timeout, () {
      if (!done && !completer.isCompleted) {
        done = true;
        completer.complete(
          jsonEncode({'__error': 'Seanime JS timeout on $methodName'}),
        );
      }
    });

    hostPort.listen((message) async {
      if (done) return;
      if (message is SendPort) {
        workerPort = message;
        return;
      }
      if (message is! Map) return;
      final kind = message['kind']?.toString();
      switch (kind) {
        case 'result':
          done = true;
          if (!completer.isCompleted) {
            if (message['error'] != null) {
              completer.complete(
                jsonEncode({'__error': message['error'].toString()}),
              );
            } else {
              completer.complete(message['data']);
            }
          }
          break;
        case 'log':
          Logger.log(message['message']?.toString() ?? '');
          break;
        case 'fetch':
          final id = message['id'] as int;
          String response;
          try {
            response = await FetchBridge.executeFetch(
              message['url']?.toString() ?? '',
              message['method']?.toString() ?? 'GET',
              message['headers']?.toString() ?? '{}',
              message['bodyKind']?.toString() ?? 'NONE',
              message['bodyValue']?.toString() ?? '',
              message['followRedirects'] == true,
            );
          } catch (e) {
            response = jsonEncode({
              'status': 0,
              'statusText': e.toString(),
              'headers': <String, String>{},
              'body': '',
              'url': message['url']?.toString() ?? '',
            });
          }
          if (!done) {
            workerPort?.send({'kind': 'fetch_reply', 'id': id, 'data': response});
          }
          break;
      }
    });

    dynamic raw;
    try {
      isolate = await Isolate.spawn(
        _seanimeWorkerMain,
        {
          'sendPort': hostPort.sendPort,
          'sourceId': sourceId,
          'fullScript': fullScript,
          'userPrefsJson': jsonEncode(userPrefs ?? {}),
          'callArgsJson': jsonEncode(args),
        },
        debugName: 'Seanime[$sourceId].$methodName',
      );
      raw = await completer.future;
    } finally {
      done = true;
      timer.cancel();
      hostPort.close();
      isolate?.kill(priority: Isolate.immediate);
    }

    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is Map && decoded['__error'] != null) {
      Logger.log(
          'SeanimeJsRuntime[$sourceId].$methodName error: ${decoded['__error']}');
      throw Exception(decoded['__error'].toString());
    }
    if (decoded is Map && decoded['__ok'] == true) {
      return decoded['data'];
    }
    return decoded;
  }
}

Future<void> _seanimeWorkerMain(Map<String, dynamic> init) async {
  final SendPort hostSendPort = init['sendPort'] as SendPort;
  final String sourceId = init['sourceId'] as String;
  final String fullScript = init['fullScript'] as String;
  final String userPrefsJson = init['userPrefsJson'] as String;
  final String callArgsJson = init['callArgsJson'] as String;

  final workerPort = ReceivePort();
  hostSendPort.send(workerPort.sendPort);

  int nextFetchId = 1;
  final pendingFetches = <int, Completer<String>>{};

  workerPort.listen((message) {
    if (message is! Map) return;
    if (message['kind'] == 'fetch_reply') {
      final id = message['id'] as int;
      pendingFetches.remove(id)?.complete(message['data']?.toString() ?? '');
    }
  });

  Future<String> remoteFetch(
    dynamic url,
    dynamic method,
    dynamic headers,
    dynamic kind,
    dynamic val,
    dynamic red,
  ) {
    final id = nextFetchId++;
    final completer = Completer<String>();
    pendingFetches[id] = completer;
    hostSendPort.send({
      'kind': 'fetch',
      'id': id,
      'url': url?.toString() ?? '',
      'method': method?.toString() ?? 'GET',
      'headers': headers?.toString() ?? '{}',
      'bodyKind': kind?.toString() ?? 'NONE',
      'bodyValue': val?.toString() ?? '',
      'followRedirects': red == true,
    });
    return completer.future;
  }

  final runtime = getJavascriptRuntime();
  final domBridge = DomBridge();
  final resultCompleter = Completer<dynamic>();
  Timer? jobTimer;

  try {
    final setToGlobal = runtime
        .evaluate('(key, val) => { this[key] = val; }')
        .rawResult as JSInvokable;
    setToGlobal.invoke(['__get_scraper_id', () => sourceId]);
    setToGlobal.invoke(['__get_scraper_settings', () => userPrefsJson]);
    setToGlobal.invoke(['__get_user_prefs', () => userPrefsJson]);
    setToGlobal.invoke(['__get_tmdb_api_key', () => '']);
    setToGlobal.invoke(['__get_call_args', () => callArgsJson]);
    setToGlobal.invoke([
      '__capture_result',
      (dynamic res) {
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(res);
        }
      }
    ]);
    setToGlobal.invoke(['__native_fetch', remoteFetch]);
    setToGlobal.invoke(['__cheerio_load', (dynamic html) => domBridge.load(html?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_select', (dynamic docId, dynamic sel) => domBridge.select(docId?.toString() ?? '', sel?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_find', (dynamic docId, dynamic parentId, dynamic sel) => domBridge.find(docId?.toString() ?? '', parentId?.toString() ?? '', sel?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_text', (dynamic docId, dynamic idsCsv) => domBridge.text(docId?.toString() ?? '', idsCsv?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_inner_html', (dynamic docId, dynamic id) => domBridge.innerHtml(docId?.toString() ?? '', id?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_html', (dynamic docId, dynamic id) => domBridge.html(docId?.toString() ?? '', id?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_attr', (dynamic docId, dynamic id, dynamic name) => domBridge.attr(docId?.toString() ?? '', id?.toString() ?? '', name?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_next', (dynamic docId, dynamic id) => domBridge.next(docId?.toString() ?? '', id?.toString() ?? '')]);
    setToGlobal.invoke(['__cheerio_prev', (dynamic docId, dynamic id) => domBridge.prev(docId?.toString() ?? '', id?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_digest_hex_raw', (dynamic algo, dynamic hex) => CryptoBridge.digest(algo?.toString() ?? '', hex?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_hmac_hex_raw', (dynamic algo, dynamic key, dynamic hex) => CryptoBridge.hmac(algo?.toString() ?? '', key?.toString() ?? '', hex?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_pbkdf2_hex', (dynamic pass, dynamic salt, dynamic iter, dynamic keySize, dynamic algo) => CryptoBridge.pbkdf2(pass?.toString() ?? '', salt?.toString() ?? '', int.tryParse(iter?.toString() ?? '') ?? 1000, int.tryParse(keySize?.toString() ?? '') ?? 256, algo?.toString() ?? 'SHA-256')]);
    setToGlobal.invoke(['__crypto_aes_encrypt_hex', (dynamic mode, dynamic key, dynamic iv, dynamic data) => CryptoBridge.aesEncrypt(mode?.toString() ?? '', key?.toString() ?? '', iv?.toString() ?? '', data?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_aes_decrypt_hex', (dynamic mode, dynamic key, dynamic iv, dynamic data) => CryptoBridge.aesDecrypt(mode?.toString() ?? '', key?.toString() ?? '', iv?.toString() ?? '', data?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_get_random_values_hex', (dynamic len) => CryptoBridge.getRandomValues(int.tryParse(len?.toString() ?? '') ?? 16)]);
    setToGlobal.invoke(['__crypto_utf8_to_hex', (dynamic str) => CryptoBridge.utf8ToHex(str?.toString() ?? '')]);
    setToGlobal.invoke(['__crypto_hex_to_utf8', (dynamic hex) => CryptoBridge.hexToUtf8(hex?.toString() ?? '')]);
    setToGlobal.invoke(['__parse_url', (dynamic url, dynamic base) => SeanimeJsRuntime._parseUrl(url?.toString() ?? '', base?.toString() ?? '')]);
    SeanimeJsRuntime._freeJs(setToGlobal);

    final evalResult = runtime.evaluate(fullScript);
    if (evalResult.isError) {
      final errStr = evalResult.stringResult;
      final m = RegExp(r'<eval>:(\d+)').firstMatch(errStr);
      if (m != null) {
        final lineNo = int.tryParse(m.group(1) ?? '') ?? 0;
        final lines = fullScript.split('\n');
        if (lineNo > 0 && lineNo <= lines.length) {
          final start = (lineNo - 2).clamp(0, lines.length - 1);
          final end = (lineNo + 1).clamp(0, lines.length);
          hostSendPort.send({
            'kind': 'log',
            'message':
                'Seanime[$sourceId] JS error context:\n${lines.sublist(start, end).join('\n')}',
          });
        }
      }
      throw Exception('JS compile/eval error: $errStr');
    }

    jobTimer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      try {
        runtime.executePendingJob();
      } catch (_) {}
    });

    final raw = await resultCompleter.future;
    hostSendPort.send({'kind': 'result', 'data': raw});
  } catch (e) {
    hostSendPort.send({'kind': 'result', 'error': e.toString()});
  } finally {
    jobTimer?.cancel();
    domBridge.clear();
    for (final c in pendingFetches.values) {
      if (!c.isCompleted) c.complete('');
    }
    pendingFetches.clear();
    workerPort.close();
    try {
      runtime.dispose();
    } catch (_) {}
  }
}
