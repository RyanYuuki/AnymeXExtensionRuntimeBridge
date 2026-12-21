import 'dart:async';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';

class SeanimeSourceMethods extends SourceMethods {
  @override
  final SeanimeSource source;

  SeanimeSourceMethods(Source source) : source = source as SeanimeSource;

  bool get _isManga =>
      source.extensionType == 'manga-provider' ||
      source.itemType == ItemType.manga;

  String get _payload {
    final p = source.payload;
    if (p != null && p.isNotEmpty) return p;
    final cached = getVal<String>('seanime_payload_${source.id}');
    if (cached != null && cached.isNotEmpty) return cached;
    throw Exception('Seanime extension payload not found for ${source.id}');
  }

  Map<String, dynamic> _getUserPrefs() {
    final prefs = <String, dynamic>{};
    final fields = source.userConfig?['fields'];
    if (fields is List) {
      for (final f in fields) {
        if (f is Map && f['name'] != null) {
          final key = f['name'].toString();
          final saved = getVal<dynamic>('seanime_pref_${source.id}_$key');
          if (saved != null) {
            prefs[key] = saved;
          } else if (f['default'] != null) {
            prefs[key] = f['default'];
          }
        }
      }
    }
    return prefs;
  }

  Future<dynamic> _call(String method, [List<dynamic> args = const []]) {
    return SeanimeJsRuntime.invokeMethod(
      sourceId: source.id ?? '',
      payload: _payload,
      methodName: method,
      args: args,
      userPrefs: _getUserPrefs(),
    );
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    return search('', page, [], parameters: parameters);
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    return Pages(list: [], hasNextPage: false);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    final opts = <String, dynamic>{
      'query': query,
      'dub': false,
      if (!_isManga)
        'media': {
          'id': 0,
          'romajiTitle': query,
          'englishTitle': query,
          'synonyms': <String>[],
          'format': 'TV',
          'status': 'RELEASING',
          'isAdult': false,
        },
    };
    final res = await _call('search', [opts]);
    if (res is! List) {
      return Pages(list: [], hasNextPage: false);
    }

    final list = res.whereType<Map>().map((item) {
      final m = Map<String, dynamic>.from(item);
      return XMedia(
        title: m['title']?.toString() ?? '',
        url: m['id']?.toString() ?? m['url']?.toString() ?? '',
        cover: m['image']?.toString() ??
            m['cover']?.toString() ??
            m['poster']?.toString() ??
            '',
      );
    }).toList();

    return Pages(list: list, hasNextPage: false);
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final targetId = media.url ?? media.title ?? '';
    final method = _isManga ? 'findChapters' : 'findEpisodes';
    final res = await _call(method, [targetId]);

    final episodes = <XEpisode>[];
    if (res is List) {
      for (final item in res) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        if (_isManga) {
          final chNum = m['chapter']?.toString() ?? '';
          final title = m['title']?.toString();
          episodes.add(
            XEpisode(
              name: (title != null && title.isNotEmpty)
                  ? title
                  : (chNum.isNotEmpty ? 'Chapter $chNum' : 'Chapter'),
              url: m['id']?.toString() ?? m['url']?.toString() ?? '',
              episodeNumber: chNum,
              scanlator: m['group']?.toString(),
              description: m['language']?.toString(),
            ),
          );
        } else {
          final epNum = m['number']?.toString() ?? '';
          final title = m['title']?.toString();
          episodes.add(
            XEpisode(
              name: (title != null && title.isNotEmpty)
                  ? title
                  : (epNum.isNotEmpty ? 'Episode $epNum' : 'Episode'),
              url: m['id']?.toString() ?? m['url']?.toString() ?? '',
              episodeNumber: epNum,
              description: m['url']?.toString(),
            ),
          );
        }
      }
    }

    return XMedia(
      title: media.title,
      url: media.url,
      cover: media.cover,
      description: media.description,
      author: media.author,
      artist: media.artist,
      genre: media.genre,
      episodes: episodes,
    );
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async {
    if (!_isManga) return [];
    final res = await _call('findChapterPages', [episode.url ?? '']);
    if (res is! List) return [];

    return res.whereType<Map>().map((item) {
      final m = Map<String, dynamic>.from(item);
      final rawHeaders = m['headers'];
      Map<String, String>? headers;
      if (rawHeaders is Map) {
        headers = rawHeaders.map(
          (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
        );
      }
      return PageUrl(
        m['url']?.toString() ?? '',
        headers: headers,
      );
    }).toList();
  }

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async {
    if (_isManga) return [];
    List<String> serverNames = ['default'];
    try {
      final settings = await _call('getSettings');
      if (settings is Map && settings['episodeServers'] is List) {
        final servers = (settings['episodeServers'] as List)
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList();
        if (servers.isNotEmpty) {
          serverNames = servers;
        }
      }
    } catch (_) {}

    final epPayload = {
      'id': episode.url ?? '',
      'number': num.tryParse(episode.episodeNumber) ?? 1,
      'url': episode.description ?? episode.url ?? '',
      'title': episode.name ?? '',
      'provider': source.id ?? '',
    };

    final allVideos = <Video>[];
    for (final serverName in serverNames) {
      try {
        final res = await _call('findEpisodeServer', [epPayload, serverName]);
        if (res is! Map) continue;

        final m = Map<String, dynamic>.from(res);
        final serverHeaders = <String, String>{};
        if (m['headers'] is Map) {
          (m['headers'] as Map).forEach((k, v) {
            serverHeaders[k.toString()] = v?.toString() ?? '';
          });
        }

        final sources = m['videoSources'];
        if (sources is! List) continue;

        for (final v in sources) {
          if (v is! Map) continue;
          final vm = Map<String, dynamic>.from(v);
          final url = vm['url']?.toString() ?? '';
          if (url.isEmpty) continue;
          final q = vm['quality']?.toString() ??
              vm['label']?.toString() ??
              'Auto';
          final quality = serverName == 'default' ? q : '$serverName - $q';
          final subs = <Track>[];
          if (vm['subtitles'] is List) {
            for (final s in (vm['subtitles'] as List)) {
              if (s is Map) {
                subs.add(Track(
                  file: s['url']?.toString(),
                  label: s['language']?.toString(),
                ));
              }
            }
          }
          allVideos.add(Video(
            url,
            quality,
            url,
            headers: serverHeaders.isNotEmpty ? serverHeaders : null,
            subtitles: subs,
          ));
        }
      } catch (_) {}
    }

    return allVideos;
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    return null;
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async {
    final fields = source.userConfig?['fields'];
    if (fields is! List) return [];

    final prefs = <SourcePreference>[];
    for (final f in fields) {
      if (f is! Map) continue;
      final fm = Map<String, dynamic>.from(f);
      final name = fm['name']?.toString() ?? '';
      if (name.isEmpty) continue;
      final label = fm['label']?.toString() ?? name;
      final type = fm['type']?.toString() ?? 'text';
      final def = fm['default']?.toString() ?? '';
      final saved = getVal<dynamic>('seanime_pref_${source.id}_$name');

      if (type == 'switch') {
        prefs.add(SourcePreference(
          key: name,
          type: 'switch',
          switchPreferenceCompat: SwitchPreferenceCompat(
            title: label,
            value: saved is bool ? saved : (def == 'true'),
          ),
        ));
      } else if (type == 'select' && fm['options'] is List) {
        final opts = (fm['options'] as List).whereType<Map>().toList();
        final entries = opts.map((o) => o['label']?.toString() ?? '').toList();
        final values = opts.map((o) => o['value']?.toString() ?? '').toList();
        final curVal = saved?.toString() ?? def;
        final idx = values.indexOf(curVal);
        prefs.add(SourcePreference(
          key: name,
          type: 'list',
          listPreference: ListPreference(
            title: label,
            entries: entries,
            entryValues: values,
            valueIndex: idx >= 0 ? idx : 0,
          ),
        ));
      } else {
        prefs.add(SourcePreference(
          key: name,
          type: 'editText',
          editTextPreference: EditTextPreference(
            title: label,
            text: saved?.toString() ?? def,
            value: saved?.toString() ?? def,
          ),
        ));
      }
    }
    return prefs;
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    final key = pref.key;
    if (key == null || key.isEmpty) return false;
    setVal('seanime_pref_${source.id}_$key', value);
    return true;
  }
}
