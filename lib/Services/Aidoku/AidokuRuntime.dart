import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../Engines/WasmEngine/WasmEngine.dart';
import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../Mangayomi/http/m_client.dart';
import 'AidokuHost.dart';
import 'AidokuPostcard.dart';

class AidokuRuntime {
  final String sourceId;
  final String wasmPath;

  Isolate? _isolate;
  ReceivePort? _hostPort;
  SendPort? _workerPort;
  Completer<void>? _readyCompleter;
  int _nextReqId = 1;
  final Map<int, Completer<dynamic>> _pending = {};
  http.Client? _httpClient;

  AidokuRuntime({required this.sourceId, required this.wasmPath});

  http.Client get _http => _httpClient ??= MClient.init();

  Future<SendPort> _ensureWorker() async {
    if (_workerPort != null) return _workerPort!;
    if (_readyCompleter != null) {
      await _readyCompleter!.future;
      return _workerPort!;
    }

    final ready = Completer<void>();
    _readyCompleter = ready;
    final port = ReceivePort();
    _hostPort = port;

    port.listen((message) async {
      if (message is SendPort) {
        _workerPort = message;
        if (!ready.isCompleted) ready.complete();
        return;
      }
      if (message is! Map) return;
      final kind = message['kind']?.toString();
      switch (kind) {
        case 'result':
          final id = message['id'] as int;
          final completer = _pending.remove(id);
          if (completer != null && !completer.isCompleted) {
            if (message['error'] != null) {
              completer.completeError(Exception(message['error'].toString()));
            } else {
              completer.complete(message['data']);
            }
          }
          break;
        case 'log':
          Logger.log(message['message']?.toString() ?? '');
          break;
        case 'defaults_set':
          final key = message['key']?.toString() ?? '';
          final val = message['value'];
          if (val == null) {
            await KvStore.remove('aidoku_pref_${sourceId}_$key');
          } else {
            await KvStore.set('aidoku_pref_${sourceId}_$key', val);
          }
          break;
        case 'defaults_get':
          final id = message['id'] as int;
          final key = message['key']?.toString() ?? '';
          final val = getVal<dynamic>('aidoku_pref_${sourceId}_$key');
          _workerPort?.send({'kind': 'reply', 'id': id, 'data': val});
          break;
        case 'net_send':
          final id = message['id'] as int;
          final reply = await _handleNetSend(message);
          _workerPort?.send({'kind': 'reply', 'id': id, 'data': reply});
          break;
      }
    });

    _isolate = await Isolate.spawn(
      _aidokuWorkerMain,
      {
        'sendPort': port.sendPort,
        'sourceId': sourceId,
        'wasmPath': wasmPath,
      },
      debugName: 'Aidoku[$sourceId]',
    );

    await ready.future;
    return _workerPort!;
  }

  Future<Map<String, dynamic>> _handleNetSend(Map message) async {
    final method = message['method']?.toString() ?? 'GET';
    final url = message['url']?.toString() ?? '';
    final rawHeaders = message['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        headers[k.toString()] = v.toString();
      });
    }
    final body = message['body'] is Uint8List ? message['body'] as Uint8List : null;

    try {
      final httpReq = http.Request(method, Uri.parse(url));
      httpReq.headers.addAll(headers);
      if (!httpReq.headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
        httpReq.headers['User-Agent'] =
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
      }
      if (body != null && body.isNotEmpty) {
        httpReq.bodyBytes = body;
      }
      final streamed = await _http.send(httpReq);
      final resp = await http.Response.fromStream(streamed);
      return {
        'code': 0,
        'statusCode': resp.statusCode,
        'finalUrl': resp.request?.url.toString() ?? url,
        'bodyBytes': resp.bodyBytes,
        'headers': resp.headers,
      };
    } catch (e) {
      Logger.log('Aidoku[$sourceId] net.send error: $e');
      return {
        'code': -10,
        'statusCode': 500,
        'bodyBytes': Uint8List(0),
        'headers': <String, String>{},
      };
    }
  }

  Future<dynamic> _invoke(String op, Map<String, dynamic> args) async {
    final port = await _ensureWorker();
    final id = _nextReqId++;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    port.send({'kind': 'call', 'id': id, 'op': op, 'args': args});
    return completer.future;
  }

  Future<Map<String, dynamic>> getMangaList({
    String query = '',
    int page = 1,
  }) async {
    final res = await _invoke('getMangaList', {'query': query, 'page': page});
    if (res is Map) return Map<String, dynamic>.from(res);
    return {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> getMangaListing({
    required Map<String, dynamic> listing,
    int page = 1,
  }) async {
    final res = await _invoke(
      'getMangaListing',
      {'listing': listing, 'page': page},
    );
    if (res is Map) return Map<String, dynamic>.from(res);
    return {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> getMangaDetails(
    String mangaId, {
    String title = '',
  }) async {
    final res = await _invoke(
      'getMangaDetails',
      {'mangaId': mangaId, 'title': title},
    );
    if (res is Map) return Map<String, dynamic>.from(res);
    return {'id': mangaId};
  }

  Future<List<Map<String, dynamic>>> getChapterList(
    String mangaId, {
    String title = '',
  }) async {
    final res = await _invoke(
      'getChapterList',
      {'mangaId': mangaId, 'title': title},
    );
    if (res is List) {
      return res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  Future<List<Map<String, dynamic>>> getPageList(
    String mangaId,
    String chapterId,
  ) async {
    final res = await _invoke(
      'getPageList',
      {'mangaId': mangaId, 'chapterId': chapterId},
    );
    if (res is List) {
      return res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  void dispose() {
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(Exception('AidokuRuntime disposed'));
      }
    }
    _pending.clear();
    _hostPort?.close();
    _hostPort = null;
    _workerPort = null;
    _readyCompleter = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _httpClient?.close();
    _httpClient = null;
  }
}

Future<void> _aidokuWorkerMain(Map<String, dynamic> init) async {
  final SendPort hostSendPort = init['sendPort'] as SendPort;
  final String sourceId = init['sourceId'] as String;
  final String wasmPath = init['wasmPath'] as String;

  final workerPort = ReceivePort();
  hostSendPort.send(workerPort.sendPort);

  int nextBridgeId = 1;
  final pendingReplies = <int, Completer<dynamic>>{};
  final v8ChapterCache = <String, List<Map<String, dynamic>>>{};

  Future<dynamic> bridgeCall(Map<String, dynamic> payload) {
    final id = nextBridgeId++;
    final completer = Completer<dynamic>();
    pendingReplies[id] = completer;
    payload['id'] = id;
    hostSendPort.send(payload);
    return completer.future;
  }

  void log(String msg) {
    hostSendPort.send({'kind': 'log', 'message': msg});
  }

  final host = AidokuHost(
    sourceId,
    logHandler: log,
    defaultsGetHandler: (key) => bridgeCall({'kind': 'defaults_get', 'key': key}),
    defaultsSetHandler: (key, value) {
      hostSendPort.send({'kind': 'defaults_set', 'key': key, 'value': value});
    },
    netSendHandler: (method, url, headers, body) async {
      final res = await bridgeCall({
        'kind': 'net_send',
        'method': method,
        'url': url,
        'headers': headers,
        'body': body,
      });
      return res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{
              'code': -10,
              'statusCode': 500,
              'bodyBytes': Uint8List(0),
              'headers': <String, String>{},
            };
    },
  );

  WasmEngine? engine;
  bool isV8 = false;

  Future<WasmEngine> ensureLoaded() async {
    if (engine != null) return engine!;
    final file = File(wasmPath);
    if (!await file.exists()) {
      throw Exception('Aidoku Wasm file not found: $wasmPath');
    }
    final bytes = await file.readAsBytes();
    final inst = await WasmEngine.instantiate(bytes, host.buildImports());
    host.engine = inst;
    engine = inst;
    isV8 = inst.hasExport('get_manga_update') && inst.hasExport('free_result');
    if (inst.hasExport('start')) {
      await inst.call('start');
    } else if (inst.hasExport('initialize')) {
      await inst.call('initialize');
    }
    return inst;
  }

  Future<Uint8List?> readV8Result(WasmEngine inst, int ptr) async {
    if (ptr == -1) return null;
    if (ptr < 0) {
      throw StateError('Aidoku Wasm call failed with code $ptr');
    }
    if (ptr == 0) return null;
    try {
      final len = inst.readInt32(ptr);
      if (len == -1) {
        final total = inst.readInt32(ptr + 8);
        if (total > 12) {
          final msg = utf8.decode(inst.readBytes(ptr + 12, total - 12), allowMalformed: true);
          throw StateError(msg);
        }
        throw StateError('Aidoku Wasm returned error');
      }
      if (len <= 8) return Uint8List(0);
      return inst.readBytes(ptr + 8, len - 8);
    } finally {
      try {
        await inst.call('free_result', [ptr]);
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> doGetMangaList(String query, int page) async {
    final inst = await ensureLoaded();
    if (isV8) {
      if (!inst.hasExport('get_search_manga_list')) {
        return {'manga': <dynamic>[], 'hasMore': false};
      }
      final queryRid = query.isNotEmpty
          ? host.store(Uint8List.fromList(utf8.encode(query)))
          : -1;
      final filtersRid = host.store(PostcardEncoder.encodeEmptyFilters());
      try {
        final ptr = (await inst.call(
                'get_search_manga_list', [queryRid, page, filtersRid]))
            as int? ?? -1;
        final payload = await readV8Result(inst, ptr);
        if (payload == null || payload.isEmpty) {
          return {'manga': <dynamic>[], 'hasMore': false};
        }
        return PostcardDecoder.decodeMangaPageResult(payload);
      } catch (e) {
        log('Aidoku v8 get_search_manga_list failed for $sourceId: $e');
        return {'manga': <dynamic>[], 'hasMore': false};
      } finally {
        if (queryRid >= 0) host.remove(queryRid);
        host.remove(filtersRid);
      }
    }
    if (!inst.hasExport('get_manga_list')) {
      return {'manga': <dynamic>[], 'hasMore': false};
    }
    final filters = <Map<String, dynamic>>[];
    if (query.isNotEmpty) {
      filters.add({'type': 0, 'name': 'Title', 'value': query});
    }
    final filtersRid = host.store(filters);
    final resRid =
        (await inst.call('get_manga_list', [filtersRid, page])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(filtersRid);
    host.remove(resRid);
    return res is Map
        ? Map<String, dynamic>.from(res)
        : {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> doGetMangaListing(
    Map<String, dynamic> listing,
    int page,
  ) async {
    final inst = await ensureLoaded();
    if (isV8) {
      if (!inst.hasExport('get_manga_list')) {
        return doGetMangaList('', page);
      }
      final listingRid = host.store(PostcardEncoder.encodeListing(listing));
      try {
        final ptr = (await inst.call('get_manga_list', [listingRid, page]))
            as int? ?? -1;
        final payload = await readV8Result(inst, ptr);
        if (payload == null || payload.isEmpty) {
          return {'manga': <dynamic>[], 'hasMore': false};
        }
        return PostcardDecoder.decodeMangaPageResult(payload);
      } catch (e) {
        log('Aidoku v8 get_manga_list failed for $sourceId: $e');
        return {'manga': <dynamic>[], 'hasMore': false};
      } finally {
        host.remove(listingRid);
      }
    }
    if (!inst.hasExport('get_manga_listing')) {
      return doGetMangaList('', page);
    }
    final listingRid = host.store(listing);
    final resRid =
        (await inst.call('get_manga_listing', [listingRid, page])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(listingRid);
    host.remove(resRid);
    return res is Map
        ? Map<String, dynamic>.from(res)
        : {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> doGetMangaDetails(
    String mangaId, {
    String title = '',
  }) async {
    final inst = await ensureLoaded();
    if (isV8) {
      final mangaRid = host.store(
        PostcardEncoder.encodeManga({'key': mangaId, 'title': title}),
      );
      try {
        final ptr = (await inst.call('get_manga_update', [mangaRid, 1, 1]))
            as int? ?? -1;
        final payload = await readV8Result(inst, ptr);
        if (payload == null || payload.isEmpty) return {'id': mangaId};
        final decoded = PostcardDecoder.decodeManga(payload);
        final chapters = decoded['chapters'];
        if (chapters is List) {
          v8ChapterCache[mangaId] = chapters
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return decoded;
      } catch (e) {
        log('Aidoku v8 get_manga_update failed for $sourceId: $e');
        return {'id': mangaId};
      } finally {
        host.remove(mangaRid);
      }
    }
    if (!inst.hasExport('get_manga_details')) {
      log('Aidoku $sourceId missing export get_manga_details');
      return {'id': mangaId};
    }
    final mangaRid = host.store({'id': mangaId, 'url': mangaId});
    final resRid =
        (await inst.call('get_manga_details', [mangaRid])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(mangaRid);
    host.remove(resRid);
    return res is Map ? Map<String, dynamic>.from(res) : {'id': mangaId};
  }

  Future<List<Map<String, dynamic>>> doGetChapterList(
    String mangaId, {
    String title = '',
  }) async {
    final inst = await ensureLoaded();
    if (isV8) {
      final cached = v8ChapterCache[mangaId];
      if (cached != null) return cached;
      final mangaRid = host.store(
        PostcardEncoder.encodeManga({'key': mangaId, 'title': title}),
      );
      try {
        final ptr = (await inst.call('get_manga_update', [mangaRid, 0, 1]))
            as int? ?? -1;
        final payload = await readV8Result(inst, ptr);
        if (payload == null || payload.isEmpty) return [];
        final decoded = PostcardDecoder.decodeManga(payload);
        final chapters = decoded['chapters'];
        if (chapters is List) {
          final list = chapters
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          v8ChapterCache[mangaId] = list;
          return list;
        }
        return [];
      } catch (e) {
        log('Aidoku v8 get_manga_update(chapters) failed for $sourceId: $e');
        return [];
      } finally {
        host.remove(mangaRid);
      }
    }
    if (!inst.hasExport('get_chapter_list')) {
      log('Aidoku $sourceId missing export get_chapter_list');
      return [];
    }
    final mangaRid = host.store({'id': mangaId, 'url': mangaId});
    final resRid =
        (await inst.call('get_chapter_list', [mangaRid])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(mangaRid);
    host.remove(resRid);
    if (res is List) {
      return res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  Future<List<Map<String, dynamic>>> doGetPageList(
    String mangaId,
    String chapterId,
  ) async {
    final inst = await ensureLoaded();
    if (isV8) {
      if (!inst.hasExport('get_page_list')) return [];
      final cachedChapters = v8ChapterCache[mangaId];
      Map<String, dynamic> chapterMap = {'key': chapterId};
      if (cachedChapters != null) {
        for (final c in cachedChapters) {
          if (c['key']?.toString() == chapterId || c['id']?.toString() == chapterId) {
            chapterMap = c;
            break;
          }
        }
      }
      final mangaRid = host.store(
        PostcardEncoder.encodeManga({'key': mangaId, 'title': ''}),
      );
      final chRid = host.store(
        PostcardEncoder.encodeChapter(chapterMap),
      );
      try {
        final ptr = (await inst.call('get_page_list', [mangaRid, chRid]))
            as int? ?? -1;
        final payload = await readV8Result(inst, ptr);
        if (payload == null || payload.isEmpty) return [];
        final pages = PostcardDecoder.decodePageList(payload);
        if (inst.hasExport('get_image_request')) {
          for (final page in pages) {
            final url = page['url']?.toString() ?? '';
            if (url.isEmpty) continue;
            final urlRid = host.store(Uint8List.fromList(utf8.encode(url)));
            final ctxMap = page['context'] is Map
                ? Map<String, String>.from(
                    (page['context'] as Map).map((k, v) => MapEntry(k.toString(), v.toString())),
                  )
                : <String, String>{};
            final ctxRid = ctxMap.isNotEmpty
                ? host.store(PostcardEncoder.encodeStringMap(ctxMap))
                : -1;
            try {
              final reqPtr = (await inst.call('get_image_request', [urlRid, ctxRid])) as int? ?? -1;
              final reqPayload = await readV8Result(inst, reqPtr);
              if (reqPayload != null && reqPayload.isNotEmpty) {
                final dec = PostcardDecoder(reqPayload);
                final reqUrl = dec.readString();
                final reqHeaders = dec.readOption<Map<String, String>>(dec.readStringMap);
                if (reqUrl.isNotEmpty) page['url'] = reqUrl;
                if (reqHeaders != null && reqHeaders.isNotEmpty) {
                  page['context'] = reqHeaders;
                  page['headers'] = reqHeaders;
                }
              }
            } catch (_) {
            } finally {
              host.remove(urlRid);
              if (ctxRid >= 0) host.remove(ctxRid);
            }
          }
        }
        return pages;
      } catch (e) {
        log('Aidoku v8 get_page_list failed for $sourceId: $e');
        return [];
      } finally {
        host.remove(mangaRid);
        host.remove(chRid);
      }
    }
    if (!inst.hasExport('get_page_list')) {
      log('Aidoku $sourceId missing export get_page_list');
      return [];
    }
    final chRid =
        host.store({'id': chapterId, 'url': chapterId, 'mangaId': mangaId});
    final resRid = (await inst.call('get_page_list', [chRid])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(chRid);
    host.remove(resRid);
    if (res is List) {
      return res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  workerPort.listen((message) async {
    if (message is! Map) return;
    final kind = message['kind']?.toString();
    if (kind == 'reply') {
      final id = message['id'] as int;
      pendingReplies.remove(id)?.complete(message['data']);
      return;
    }
    if (kind != 'call') return;

    final id = message['id'] as int;
    final op = message['op']?.toString() ?? '';
    final args = message['args'] is Map
        ? Map<String, dynamic>.from(message['args'] as Map)
        : <String, dynamic>{};

    try {
      dynamic data;
      switch (op) {
        case 'getMangaList':
          data = await doGetMangaList(
            args['query']?.toString() ?? '',
            (args['page'] as num?)?.toInt() ?? 1,
          );
          break;
        case 'getMangaListing':
          data = await doGetMangaListing(
            Map<String, dynamic>.from(args['listing'] as Map),
            (args['page'] as num?)?.toInt() ?? 1,
          );
          break;
        case 'getMangaDetails':
          data = await doGetMangaDetails(
            args['mangaId']?.toString() ?? '',
            title: args['title']?.toString() ?? '',
          );
          break;
        case 'getChapterList':
          data = await doGetChapterList(
            args['mangaId']?.toString() ?? '',
            title: args['title']?.toString() ?? '',
          );
          break;
        case 'getPageList':
          data = await doGetPageList(
            args['mangaId']?.toString() ?? '',
            args['chapterId']?.toString() ?? '',
          );
          break;
      }
      hostSendPort.send({'kind': 'result', 'id': id, 'data': data});
    } catch (e) {
      hostSendPort.send({'kind': 'result', 'id': id, 'error': e.toString()});
    }
  });
}
