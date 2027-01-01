import '../../Extensions/SourceMethods.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../../Models/XEpisode.dart';
import '../../Models/XMedia.dart';
import '../Shared/HlsAudioFixer.dart';
import 'Models/YorinSource.dart';
import 'YorinRuntime.dart';

class YorinSourceMethods extends SourceMethods {
  @override
  final YorinSource source;

  YorinSourceMethods(Source source) : source = source as YorinSource;

  Pages _mapPages(dynamic raw) {
    if (raw is! Map) return Pages(list: const [], hasNextPage: false);
    final list = <XMedia>[];
    final items = raw['list'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        list.add(XMedia(
          title: m['name']?.toString() ?? '',
          url: m['link']?.toString() ?? '',
          cover: m['imageUrl']?.toString() ?? '',
          description: m['description']?.toString(),
          author: m['author']?.toString(),
          artist: m['artist']?.toString(),
          genre: (m['genre'] as List?)?.map((e) => e.toString()).toList(),
        ));
      }
    }
    return Pages(list: list, hasNextPage: raw['hasNextPage'] == true);
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final res = await YorinRuntime.call(
      source: source,
      method: 'popular',
      args: [page],
    );
    return _mapPages(res);
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    if (source.supportsLatest == false) {
      return getPopular(page, parameters: parameters);
    }
    final res = await YorinRuntime.call(
      source: source,
      method: 'latest',
      args: [page],
    );
    return _mapPages(res);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    if (filters.isNotEmpty && !source.isMedia) {
      final res = await YorinRuntime.call(
        source: source,
        method: 'filtered',
        args: [query, page, filters],
      );
      return _mapPages(res);
    }
    final res = await YorinRuntime.call(
      source: source,
      method: 'search',
      args: [query, page, filters],
    );
    return _mapPages(res);
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final res = await YorinRuntime.call(
      source: source,
      method: 'detail',
      args: [media.url ?? ''],
      timeout: const Duration(seconds: 60),
    );
    if (res is! Map) return media;
    final m = Map<String, dynamic>.from(res);
    final rawEps = m['chapters'];
    final episodes = <XEpisode>[];
    if (rawEps is List) {
      for (var i = 0; i < rawEps.length; i++) {
        final e = rawEps[i];
        if (e is! Map) continue;
        final em = Map<String, dynamic>.from(e);
        final numVal = em['number']?.toString() ?? (rawEps.length - i).toString();
        episodes.add(XEpisode(
          name: em['name']?.toString() ?? 'Episode $numVal',
          url: em['url']?.toString() ?? '',
          episodeNumber: numVal,
          dateUpload: em['dateUpload']?.toString(),
          scanlator: em['scanlator']?.toString(),
          thumbnail: em['thumbnail']?.toString(),
        ));
      }
    }
    final trackers = <String, String>{};
    if (m['malId'] != null) trackers['mal'] = m['malId'].toString();
    if (m['anilistId'] != null) trackers['anilist'] = m['anilistId'].toString();
    return XMedia(
      title: m['name']?.toString().isNotEmpty == true
          ? m['name'].toString()
          : media.title,
      url: m['link']?.toString() ?? media.url,
      cover: m['imageUrl']?.toString().isNotEmpty == true
          ? m['imageUrl'].toString()
          : media.cover,
      description: m['description']?.toString() ?? media.description,
      author: m['author']?.toString() ?? media.author,
      artist: m['artist']?.toString() ?? media.artist,
      status: (m['status'] as num?)?.toInt() ?? media.status,
      genre: (m['genre'] as List?)?.map((e) => e.toString()).toList() ?? media.genre,
      trackers: trackers.isNotEmpty ? trackers : media.trackers,
      episodes: episodes,
    );
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async {
    final res = await YorinRuntime.call(
      source: source,
      method: 'pages',
      args: [episode.url ?? ''],
      timeout: const Duration(seconds: 60),
    );
    if (res is! List) return [];
    final out = <PageUrl>[];
    for (final item in res) {
      if (item is String && item.isNotEmpty) {
        out.add(PageUrl(item));
      } else if (item is Map) {
        final url = item['url']?.toString() ?? '';
        if (url.isEmpty) continue;
        final rawHeaders = item['headers'];
        final headers = rawHeaders is Map
            ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
            : null;
        out.add(PageUrl(url, headers: headers));
      }
    }
    return out;
  }

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async {
    final res = await YorinRuntime.call(
      source: source,
      method: 'videos',
      args: [episode.url ?? ''],
      timeout: const Duration(seconds: 60),
    );
    if (res is! List) return [];
    final out = <Video>[];
    for (final item in res) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final url = m['url']?.toString() ?? '';
      if (url.isEmpty) continue;
      final rawHeaders = m['headers'];
      final headers = rawHeaders is Map
          ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
          : null;
      final subs = <Track>[];
      if (m['subtitles'] is List) {
        for (final s in m['subtitles'] as List) {
          if (s is Map && s['file'] != null) {
            subs.add(Track(
              file: s['file'].toString(),
              label: s['label']?.toString() ?? 'Subtitle',
            ));
          }
        }
      }
      final audios = <Track>[];
      if (m['audios'] is List) {
        for (final a in m['audios'] as List) {
          if (a is Map && a['file'] != null) {
            audios.add(Track(
              file: a['file'].toString(),
              label: a['label']?.toString() ?? 'Audio',
            ));
          }
        }
      }
      final quality = m['quality']?.toString() ?? 'Auto';
      out.add(Video(
        url,
        quality,
        m['originalUrl']?.toString() ?? url,
        headers: headers,
        subtitles: subs,
        audios: audios,
      ));
    }
    return HlsAudioFixer.restoreMasterPlaylists(out);
  }

  @override
  Future<List<dynamic>> getFilterList() async {
    if (source.isMedia) return [];
    final res = await YorinRuntime.call(source: source, method: 'filters');
    return res is List ? res : [];
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async => null;

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async {
    final res = await YorinRuntime.call(source: source, method: 'settings');
    if (res is! List) return [];
    final prefs = <SourcePreference>[];
    for (final item in res) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final key = m['key']?.toString() ?? '';
      if (key.isEmpty) continue;
      final type = m['type']?.toString() ?? 'text';
      final title = m['title']?.toString() ?? key;
      final summary = m['summary']?.toString() ?? '';
      if (type == 'switch' || type == 'toggle') {
        prefs.add(SourcePreference(
          key: key,
          switchPreferenceCompat: SwitchPreferenceCompat(
            title: title,
            summary: summary,
            value: m['value'] == true,
          ),
        ));
      } else if (type == 'list') {
        final entries = (m['entries'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final values = (m['values'] as List?)?.map((e) => e.toString()).toList() ?? entries;
        final current = m['value']?.toString() ?? (values.isNotEmpty ? values.first : '');
        final idx = values.indexOf(current);
        prefs.add(SourcePreference(
          key: key,
          listPreference: ListPreference(
            title: title,
            summary: summary,
            valueIndex: idx >= 0 ? idx : 0,
            entries: entries,
            entryValues: values,
          ),
        ));
      } else if (type == 'multi') {
        final entries = (m['entries'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final values = (m['values'] as List?)?.map((e) => e.toString()).toList() ?? entries;
        final current = (m['value'] as List?)?.map((e) => e.toString()).toList() ?? [];
        prefs.add(SourcePreference(
          key: key,
          multiSelectListPreference: MultiSelectListPreference(
            title: title,
            summary: summary,
            entries: entries,
            entryValues: values,
            values: current,
          ),
        ));
      } else {
        prefs.add(SourcePreference(
          key: key,
          editTextPreference: EditTextPreference(
            title: title,
            summary: summary,
            value: m['value']?.toString() ?? '',
            dialogTitle: title,
            dialogMessage: summary,
            text: m['value']?.toString() ?? '',
          ),
        ));
      }
    }
    return prefs;
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    await YorinRuntime.call(
      source: source,
      method: 'setting',
      args: [pref.key, value],
    );
    return true;
  }
}
