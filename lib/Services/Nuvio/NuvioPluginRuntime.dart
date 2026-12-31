import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:flutter_qjs/flutter_qjs.dart';
import '../../Logger.dart';
import 'Bridges/CryptoBridge.dart';
import 'Bridges/DomBridge.dart';
import 'Bridges/FetchBridge.dart';
import 'Models/PluginManifest.dart';
import 'NuvioJsPolyfills.dart';

class NuvioPluginRuntime {
  static bool _searchPaused = false;
  static const int _maxConcurrent = 4;
  static int _activeRuns = 0;
  static final List<Completer<void>> _waiters = [];

  static Future<void> _acquireSlot() async {
    if (_activeRuns < _maxConcurrent) {
      _activeRuns++;
      return;
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    await completer.future;
  }

  static void _releaseSlot() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      next.complete();
    } else if (_activeRuns > 0) {
      _activeRuns--;
    }
  }

  static void setSearchPaused(bool paused) {
    _searchPaused = paused;
  }

  static String _parseUrl(String url, String base) {
    try {
      Uri uri;
      if (base.isNotEmpty) {
        final baseUri = Uri.parse(base);
        uri = baseUri.resolve(url);
      } else {
        uri = Uri.parse(url);
      }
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
      ref.destroy();
    } catch (_) {
      try {
        ref.free();
      } catch (_) {}
    }
  }

  static Future<dynamic> _runScriptInIsolate({
    required String fullScript,
    required String scraperId,
    required Map<String, dynamic>? scraperSettings,
    required String tmdbApiKey,
    required String callArgsJson,
    required Duration timeout,
    required bool logConsole,
  }) async {
    final hostPort = ReceivePort();
    final completer = Completer<dynamic>();
    SendPort? workerPort;
    Isolate? isolate;
    var done = false;

    final timer = Timer(timeout, () {
      if (!done && !completer.isCompleted) {
        done = true;
        completer.complete(
          jsonEncode({'ok': false, 'error': 'Execution timed out'}),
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
                jsonEncode({'ok': false, 'error': message['error'].toString()}),
              );
            } else {
              completer.complete(message['data']);
            }
          }
          break;
        case 'log':
          if (logConsole) {
            Logger.log(message['message']?.toString() ?? '');
          }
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
              redirectMode: message['redirectMode']?.toString() ?? 'follow',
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

    try {
      isolate = await Isolate.spawn(
        _nuvioWorkerMain,
        {
          'sendPort': hostPort.sendPort,
          'fullScript': fullScript,
          'scraperId': scraperId,
          'scraperSettingsJson': jsonEncode(scraperSettings ?? {}),
          'tmdbApiKey': tmdbApiKey,
          'callArgsJson': callArgsJson,
          'logConsole': logConsole,
        },
        debugName: 'Nuvio[$scraperId]',
      );
      return await completer.future;
    } finally {
      done = true;
      timer.cancel();
      hostPort.close();
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  static Future<List<PluginRuntimeResult>> executePlugin({
    required String code,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required String scraperId,
    List<String> declaredTypes = const [],
    Map<String, dynamic>? scraperSettings,
    String tmdbApiKey = '',
    Duration timeout = const Duration(seconds: 45),
  }) async {
    if (_searchPaused) {
      return [];
    }

    await _acquireSlot();
    try {
      await NuvioJsPolyfills.ensureAssetsLoaded();

      final effectiveMediaType = (mediaType == 'tv' &&
              season != null &&
              episode != null &&
              declaredTypes.any((v) => v.toLowerCase() == 'series'))
          ? 'series'
          : mediaType;

      final callArgsJson = jsonEncode({
        'tmdbId': tmdbId,
        'mediaType': effectiveMediaType,
        'season': season,
        'episode': episode,
      });

      var patchedCode = code;
      if (patchedCode.contains(
          "return { date: targetDate, title: targetTitle, dayIndex: dayIndex };")) {
        patchedCode = patchedCode.replaceAll(
          "return { date: targetDate, title: targetTitle, dayIndex: dayIndex };",
          "return { date: targetDate, title: targetTitle, showTitle: meta.name, dayIndex: dayIndex };",
        );
        patchedCode = patchedCode.replaceAll(
          "if (info.date) return { imdbId: id, releaseDate: info.date, episodeTitle: info.title, dayIndex: info.dayIndex, episode: episode };",
          "if (info.date) return { imdbId: id, releaseDate: info.date, title: info.showTitle || info.title, episodeTitle: info.title, dayIndex: info.dayIndex, episode: episode };",
        );
      }

      final fullScript = '''
async function __plugin_sleep(ms) { await new Promise(r => setTimeout(r, ms)); }
${NuvioJsPolyfills.staticPolyfillCode}
${NuvioJsPolyfills.bundledLibrariesCode}
var module = { exports: {} };
var exports = module.exports;
(function(module, exports) {
$patchedCode
})(module, exports);
${NuvioJsPolyfills.staticCallCode}
''';

      final rawResult = await _runScriptInIsolate(
        fullScript: fullScript,
        scraperId: scraperId,
        scraperSettings: scraperSettings,
        tmdbApiKey: tmdbApiKey,
        callArgsJson: callArgsJson,
        timeout: timeout,
        logConsole: true,
      );

      dynamic decoded;
      if (rawResult is String) {
        try {
          decoded = jsonDecode(rawResult);
        } catch (_) {
          decoded = [];
        }
      } else {
        decoded = rawResult;
      }

      if (decoded is Map && decoded.containsKey('ok')) {
        if (decoded['ok'] != true) {
          Logger.log('Nuvio scraper ($scraperId) error: ${decoded['error']}');
          return [];
        }
        decoded = decoded['data'];
      }

      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) =>
                PluginRuntimeResult.fromJson(Map<String, dynamic>.from(m)))
            .where((r) =>
                r.url.isNotEmpty ||
                (r.infoHash != null && r.infoHash!.isNotEmpty))
            .toList();
      }
      return [];
    } catch (e) {
      Logger.log('Error executing Nuvio scraper ($scraperId): $e');
      return [];
    } finally {
      _releaseSlot();
    }
  }

  static Future<List<PluginSettingField>> getPluginSettingsLayout({
    required String code,
    required String scraperId,
    Map<String, dynamic>? scraperSettings,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await NuvioJsPolyfills.ensureAssetsLoaded();
    try {
      final fullScript = '''
async function __plugin_sleep(ms) { await new Promise(r => setTimeout(r, ms)); }
${NuvioJsPolyfills.staticPolyfillCode}
${NuvioJsPolyfills.bundledLibrariesCode}
var module = { exports: {} };
var exports = module.exports;
(function(module, exports) {
$code
})(module, exports);
${NuvioJsPolyfills.staticSettingsCallCode}
''';

      final rawResult = await _runScriptInIsolate(
        fullScript: fullScript,
        scraperId: scraperId,
        scraperSettings: scraperSettings,
        tmdbApiKey: '',
        callArgsJson: '{}',
        timeout: timeout,
        logConsole: false,
      );

      dynamic decoded;
      if (rawResult is String) {
        try {
          decoded = jsonDecode(rawResult);
        } catch (_) {
          decoded = [];
        }
      } else {
        decoded = rawResult;
      }

      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) =>
                PluginSettingField.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (e) {
      Logger.log('Error getting settings layout ($scraperId): $e');
    }
    return [];
  }
}

Future<void> _nuvioWorkerMain(Map<String, dynamic> init) async {
  final SendPort hostSendPort = init['sendPort'] as SendPort;
  final String fullScript = init['fullScript'] as String;
  final String scraperId = init['scraperId'] as String;
  final String scraperSettingsJson = init['scraperSettingsJson'] as String;
  final String tmdbApiKey = init['tmdbApiKey'] as String;
  final String callArgsJson = init['callArgsJson'] as String;
  final bool logConsole = init['logConsole'] == true;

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
    dynamic red, [
    dynamic redMode,
  ]) {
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
      'redirectMode': redMode?.toString() ?? 'follow',
    });
    return completer.future;
  }

  final runtime = getJavascriptRuntime();
  final domBridge = DomBridge();
  final resultCompleter = Completer<dynamic>();
  Timer? jobTimer;

  try {
    final setToGlobal =
        runtime.evaluate('(key, val) => { this[key] = val; }').rawResult
            as JSInvokable;
    setToGlobal.invoke(['__get_scraper_id', () => scraperId]);
    setToGlobal.invoke(['__get_scraper_settings', () => scraperSettingsJson]);
    setToGlobal.invoke(['__get_tmdb_api_key', () => tmdbApiKey]);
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
    setToGlobal.invoke(['__parse_url', (dynamic url, dynamic base) => NuvioPluginRuntime._parseUrl(url?.toString() ?? '', base?.toString() ?? '')]);
    NuvioPluginRuntime._freeJs(setToGlobal);

    runtime.onMessage('nuvio_console_log', (dynamic args) {
      if (logConsole) {
        final text = (args is Map && args['msg'] != null)
            ? args['msg'].toString()
            : args.toString();
        hostSendPort.send({'kind': 'log', 'message': '[Nuvio JS Log] $text'});
      }
      return null;
    });
    runtime.onMessage('nuvio_console_error', (dynamic args) {
      if (logConsole) {
        final text = (args is Map && args['msg'] != null)
            ? args['msg'].toString()
            : args.toString();
        hostSendPort.send({'kind': 'log', 'message': '[Nuvio JS Error] $text'});
      }
      return null;
    });
    runtime.onMessage('nuvio_console_warn', (dynamic args) {
      if (logConsole) {
        final text = (args is Map && args['msg'] != null)
            ? args['msg'].toString()
            : args.toString();
        hostSendPort.send({'kind': 'log', 'message': '[Nuvio JS Warn] $text'});
      }
      return null;
    });

    runtime.evaluate(fullScript);

    jobTimer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      try {
        runtime.executePendingJob();
      } catch (_) {}
    });

    final rawResult = await resultCompleter.future;
    hostSendPort.send({'kind': 'result', 'data': rawResult});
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
