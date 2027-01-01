import 'dart:async';
import '../../anymex_extension_runtime_bridge.dart';

class AidokuSourceMethods extends SourceMethods {
  @override
  final AidokuSource source;

  AidokuRuntime? _runtime;

  AidokuSourceMethods(Source source) : source = source as AidokuSource;

  AidokuRuntime get _rt {
    return _runtime ??= AidokuRuntime(
      sourceId: source.id ?? '',
      wasmPath: source.wasmPath ?? '',
    );
  }

  Pages _mapMangaResult(Map<String, dynamic> res) {
    final rawList = res['manga'];
    final list = <XMedia>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final key = m['id']?.toString() ?? m['url']?.toString() ?? '';
        final title = m['title']?.toString() ?? '';
        if (key.isEmpty || title.trim().isEmpty) continue;
        list.add(XMedia(
          title: title,
          url: key,
          cover: m['cover']?.toString() ?? '',
          description: m['description']?.toString(),
          author: m['author']?.toString(),
          artist: m['artist']?.toString(),
          status: _mapStatus(m['status']),
        ));
      }
    }
    return Pages(
      list: list,
      hasNextPage: res['hasMore'] == true,
    );
  }

  static int? _mapStatus(Object? raw) {
    if (raw is! num) return null;
    return switch (raw.toInt()) {
      1 => 0,
      2 => 1,
      3 => 3,
      4 => 2,
      _ => null,
    };
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final listings = source.listings;
    if (listings != null && listings.isNotEmpty) {
      return _mapMangaResult(
          await _rt.getMangaListing(listing: listings.first, page: page));
    }
    return _mapMangaResult(await _rt.getMangaList(page: page));
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    final listings = source.listings;
    if (listings != null && listings.length > 1) {
      return _mapMangaResult(
          await _rt.getMangaListing(listing: listings[1], page: page));
    }
    return getPopular(page, parameters: parameters);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    return _mapMangaResult(await _rt.getMangaList(query: query, page: page));
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final mangaId = media.url ?? '';
    final details = await _rt.getMangaDetails(mangaId, title: media.title ?? '');
    final chaptersRaw = await _rt.getChapterList(mangaId, title: media.title ?? '');

    final episodes = chaptersRaw
        .where((c) => c['locked'] != true)
        .map((c) {
      return XEpisode(
        name: c['name']?.toString() ?? 'Chapter',
        url: c['id']?.toString() ?? c['url']?.toString() ?? '',
        episodeNumber: c['episode_number']?.toString() ?? '0',
        scanlator: c['scanlator']?.toString(),
        dateUpload: c['date_upload']?.toString(),
        thumbnail: c['thumbnail']?.toString(),
        description: mangaId,
      );
    }).toList();

    final genre = details['genre'] is List
        ? (details['genre'] as List).map((e) => e.toString()).toList()
        : media.genre;

    return XMedia(
      title: details['title']?.toString().isNotEmpty == true
          ? details['title'].toString()
          : media.title,
      url: mangaId,
      cover: details['cover']?.toString().isNotEmpty == true
          ? details['cover'].toString()
          : media.cover,
      description: details['description']?.toString() ?? media.description,
      author: details['author']?.toString() ?? media.author,
      artist: details['artist']?.toString() ?? media.artist,
      status: _mapStatus(details['status']) ?? media.status,
      genre: genre,
      episodes: episodes,
    );
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async {
    final mangaId = episode.description ?? '';
    final chapterId = episode.url ?? '';
    final pages = await _rt.getPageList(mangaId, chapterId);
    final result = <PageUrl>[];
    for (final p in pages) {
      final url = p['url']?.toString() ?? '';
      if (url.isEmpty) continue;
      final rawCtx = p['context'] ?? p['headers'];
      Map<String, String>? headers;
      if (rawCtx is Map && rawCtx.isNotEmpty) {
        headers = rawCtx.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
      result.add(PageUrl(url, headers: headers));
    }
    return result;
  }

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async {
    return [];
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    return null;
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async => [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;
}
