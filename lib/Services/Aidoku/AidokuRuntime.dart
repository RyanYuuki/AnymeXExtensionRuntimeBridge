import 'dart:io';

import '../../Engines/WasmEngine/WasmEngine.dart';
import 'AidokuHost.dart';

class AidokuRuntime {
  final String sourceId;
  final String wasmPath;
  final AidokuHost host;
  WasmEngine? _engine;

  AidokuRuntime({required this.sourceId, required this.wasmPath})
      : host = AidokuHost(sourceId);

  Future<WasmEngine> _ensureLoaded() async {
    if (_engine != null) return _engine!;
    final file = File(wasmPath);
    if (!await file.exists()) {
      throw Exception('Aidoku Wasm file not found: $wasmPath');
    }
    final bytes = await file.readAsBytes();
    final engine = await WasmEngine.instantiate(bytes, host.buildImports());
    host.engine = engine;
    _engine = engine;

    if (engine.hasExport('initialize')) {
      await engine.call('initialize');
    }
    return engine;
  }

  Future<Map<String, dynamic>> getMangaList({
    String query = '',
    int page = 1,
  }) async {
    final engine = await _ensureLoaded();
    final filters = <Map<String, dynamic>>[];
    if (query.isNotEmpty) {
      filters.add({'type': 0, 'name': 'Title', 'value': query});
    }
    final filtersRid = host.store(filters);
    final resRid = (await engine.call('get_manga_list', [filtersRid, page])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(filtersRid);
    host.remove(resRid);
    if (res is Map) {
      return Map<String, dynamic>.from(res);
    }
    return {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> getMangaListing({
    required Map<String, dynamic> listing,
    int page = 1,
  }) async {
    final engine = await _ensureLoaded();
    if (!engine.hasExport('get_manga_listing')) {
      return getMangaList(page: page);
    }
    final listingRid = host.store(listing);
    final resRid =
        (await engine.call('get_manga_listing', [listingRid, page])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(listingRid);
    host.remove(resRid);
    if (res is Map) {
      return Map<String, dynamic>.from(res);
    }
    return {'manga': <dynamic>[], 'hasMore': false};
  }

  Future<Map<String, dynamic>> getMangaDetails(String mangaId) async {
    final engine = await _ensureLoaded();
    final mangaRid = host.store({'id': mangaId, 'url': mangaId});
    final resRid =
        (await engine.call('get_manga_details', [mangaRid])) as int? ?? -1;
    final res = host.get(resRid);
    host.remove(mangaRid);
    host.remove(resRid);
    if (res is Map) {
      return Map<String, dynamic>.from(res);
    }
    return {'id': mangaId};
  }

  Future<List<Map<String, dynamic>>> getChapterList(String mangaId) async {
    final engine = await _ensureLoaded();
    final mangaRid = host.store({'id': mangaId, 'url': mangaId});
    final resRid =
        (await engine.call('get_chapter_list', [mangaRid])) as int? ?? -1;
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

  Future<List<Map<String, dynamic>>> getPageList(
      String mangaId, String chapterId) async {
    final engine = await _ensureLoaded();
    final chRid = host.store({'id': chapterId, 'url': chapterId, 'mangaId': mangaId});
    final resRid = (await engine.call('get_page_list', [chRid])) as int? ?? -1;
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

  void dispose() {
    host.clear();
    _engine = null;
  }
}
