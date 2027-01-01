import 'dart:convert';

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
import 'Models/VegaSource.dart';
import 'VegaRuntime.dart';

class VegaSourceMethods extends SourceMethods {
  @override
  final VegaSource source;

  List<Map<String, dynamic>>? _catalogCache;

  VegaSourceMethods(Source source) : source = source as VegaSource;

  Future<List<Map<String, dynamic>>> _getCatalog() async {
    final cached = _catalogCache;
    if (cached != null) return cached;
    final res = await VegaRuntime.call(source: source, method: 'catalog');
    if (res is Map && res['catalog'] is List) {
      _catalogCache = (res['catalog'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      return _catalogCache!;
    }
    return const [];
  }

  Pages _mapPosts(dynamic raw) {
    if (raw is! List) return Pages(list: const [], hasNextPage: false);
    final list = <XMedia>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final link = m['link']?.toString() ?? '';
      final title = (m['full']?.toString().isNotEmpty == true
              ? m['full'].toString()
              : m['title']?.toString()) ??
          '';
      if (link.isEmpty || title.isEmpty) continue;
      final rawImage = m['image']?.toString() ?? '';
      final cover = rawImage.startsWith('http') ? rawImage : '';
      list.add(XMedia(title: title, url: link, cover: cover));
    }
    return Pages(list: list, hasNextPage: list.isNotEmpty);
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final catalog = await _getCatalog();
    final filter = catalog.isNotEmpty ? (catalog.first['filter']?.toString() ?? '') : '';
    final res = await VegaRuntime.call(
      source: source,
      method: 'posts',
      args: [filter, page],
    );
    return _mapPosts(res);
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    final catalog = await _getCatalog();
    final filter = catalog.length > 1
        ? (catalog[1]['filter']?.toString() ?? '')
        : (catalog.isNotEmpty ? (catalog.first['filter']?.toString() ?? '') : '');
    final res = await VegaRuntime.call(
      source: source,
      method: 'posts',
      args: [filter, page],
    );
    return _mapPosts(res);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    if (query.trim().isEmpty && filters.isNotEmpty) {
      for (final f in filters) {
        if (f is Map && f['state'] is int && f['values'] is List) {
          final vals = f['values'] as List;
          final idx = f['state'] as int;
          if (idx >= 0 && idx < vals.length) {
            final selected = vals[idx];
            final filterStr = selected is Map
                ? selected['value']?.toString() ?? ''
                : selected?.toString() ?? '';
            if (filterStr.isNotEmpty) {
              final res = await VegaRuntime.call(
                source: source,
                method: 'posts',
                args: [filterStr, page],
              );
              return _mapPosts(res);
            }
          }
        }
      }
    }
    final res = await VegaRuntime.call(
      source: source,
      method: 'search',
      args: [query, page],
    );
    return _mapPosts(res);
  }

  static int? _extractSeason(String text) {
    final m = RegExp(r'(?:\bseason\s*|\bS)0*(\d{1,3})(?!\d)', caseSensitive: false)
        .firstMatch(text);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  static int? _extractEpisode(String text) {
    final m = RegExp(
      r'(?:\b(?:episodes?|ep)\.?[\s._:#-]*|(?<![a-z])E|(?<=\d)x)0*(\d{1,4})(?!\d)',
      caseSensitive: false,
    ).firstMatch(text);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final res = await VegaRuntime.call(
      source: source,
      method: 'meta',
      args: [media.url ?? ''],
      timeout: const Duration(seconds: 60),
    );
    if (res is! Map) return media;
    final m = Map<String, dynamic>.from(res);
    final rawLinks = m['linkList'] is List
        ? (m['linkList'] as List).whereType<Map>().toList()
        : const <Map>[];

    final rawType = m['type']?.toString().toLowerCase() ?? '';
    bool isSeries = rawType == 'series' || rawType == 'show' || rawType == 'tv' || rawType == 'anime';
    if (!isSeries && rawType != 'movie' && rawType != 'film') {
      isSeries = rawLinks.any((l) {
        final epLink = l['episodesLink']?.toString() ?? '';
        final direct = l['directLinks'];
        return epLink.isNotEmpty || (direct is List && direct.length > 1);
      });
    }

    final ways = <Map<String, dynamic>>[];
    for (final rawGroup in rawLinks) {
      final label = rawGroup['title']?.toString() ?? '';
      final epLink = rawGroup['episodesLink']?.toString() ?? '';
      final directLinks = rawGroup['directLinks'];
      List<dynamic> eps = const [];
      if (epLink.isNotEmpty) {
        try {
          final fetched = await VegaRuntime.call(
            source: source,
            method: 'episodes',
            args: [epLink],
            timeout: const Duration(seconds: 60),
          );
          if (fetched is List) eps = fetched;
        } catch (_) {}
      } else if (directLinks is List) {
        eps = directLinks;
      }
      for (var i = 0; i < eps.length; i++) {
        final e = eps[i];
        if (e is! Map) continue;
        final link = e['link']?.toString() ?? '';
        if (link.isEmpty) continue;
        final epTitle = e['title']?.toString() ?? '';
        ways.add({
          'label': label,
          'link': link,
          'title': epTitle,
          'image': e['image']?.toString(),
          'description': e['description']?.toString(),
          'season': _extractSeason(epTitle) ?? _extractSeason(label),
          'episode': _extractEpisode(epTitle) ?? (eps.length > 1 ? i + 1 : null),
        });
      }
    }

    final episodes = <XEpisode>[];
    if (!isSeries) {
      final dedup = <String>{};
      final movieWays = <List<String>>[];
      for (final w in ways) {
        final link = w['link'].toString();
        if (dedup.add(link)) {
          movieWays.add([w['label']?.toString() ?? '', link]);
        }
      }
      if (movieWays.isNotEmpty) {
        episodes.add(XEpisode(
          name: 'Movie',
          episodeNumber: '1',
          url: jsonEncode({'t': 'movie', 'l': movieWays}),
        ));
      }
    } else {
      final distinctSeasons = ways
          .map((w) => w['season'])
          .whereType<int>()
          .toSet();
      final oneSeason = distinctSeasons.length <= 1;
      final grouped = <String, List<Map<String, dynamic>>>{};
      for (final w in ways) {
        final s = oneSeason ? null : w['season'] as int?;
        final ep = w['episode'] as int?;
        final key = ep != null
            ? '${s ?? 0}_e_$ep'
            : '${s ?? 0}_t_${(w['title']?.toString() ?? '').toLowerCase()}';
        (grouped[key] ??= []).add(w);
      }
      grouped.forEach((_, group) {
        final first = group.first;
        final s = oneSeason ? null : first['season'] as int?;
        final epNum = first['episode']?.toString() ?? '1';
        final dedup = <String>{};
        final wayPairs = <List<String>>[];
        for (final w in group) {
          final link = w['link'].toString();
          if (dedup.add(link)) {
            wayPairs.add([w['label']?.toString() ?? '', link]);
          }
        }
        final title = first['title']?.toString() ?? '';
        episodes.add(XEpisode(
          name: title.isNotEmpty ? title : 'Episode $epNum',
          episodeNumber: epNum,
          thumbnail: first['image']?.toString(),
          description: first['description']?.toString(),
          sortMap: s != null ? {'season': s.toString()} : null,
          url: jsonEncode({'t': 'series', 'l': wayPairs}),
        ));
      });
    }

    final trackers = <String, String>{};
    final imdbId = m['imdbId']?.toString() ?? '';
    if (imdbId.startsWith('tt')) trackers['imdb'] = imdbId;
    final tmdbId = m['tmdbId']?.toString() ?? '';
    if (tmdbId.isNotEmpty && tmdbId != '0' && RegExp(r'^\d+$').hasMatch(tmdbId)) {
      trackers['tmdb'] = tmdbId;
    }

    final cover = m['image']?.toString() ?? media.cover ?? '';
    final poster = m['poster']?.toString() ?? '';
    final title = (m['full']?.toString().isNotEmpty == true
            ? m['full'].toString()
            : m['title']?.toString()) ??
        media.title;

    return XMedia(
      title: title,
      url: media.url,
      cover: cover,
      banner: poster.isNotEmpty && poster != cover ? poster : media.banner,
      description: m['synopsis']?.toString() ?? media.description,
      genre: (m['tags'] as List?)?.map((e) => e.toString()).toList() ?? media.genre,
      trackers: trackers.isNotEmpty ? trackers : media.trackers,
      episodes: episodes,
    );
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async => [];

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async {
    final rawUrl = episode.url ?? '';
    String streamType = 'series';
    final wayPairs = <List<String>>[];
    try {
      final decoded = jsonDecode(rawUrl);
      if (decoded is Map) {
        streamType = decoded['t']?.toString() ?? 'series';
        if (decoded['l'] is List) {
          for (final pair in decoded['l'] as List) {
            if (pair is List && pair.length >= 2) {
              wayPairs.add([pair[0].toString(), pair[1].toString()]);
            }
          }
        }
      }
    } catch (_) {
      if (rawUrl.isNotEmpty) wayPairs.add(['', rawUrl]);
    }

    final limited = wayPairs.take(24).toList();
    final videos = <Video>[];
    final errors = <String>[];
    final multiWay = limited.length > 1;

    for (var i = 0; i < limited.length; i += 3) {
      final batch = limited.skip(i).take(3).toList();
      await Future.wait(batch.map((pair) async {
        final label = pair[0];
        final link = pair[1];
        try {
          final res = await VegaRuntime.call(
            source: source,
            method: 'stream',
            args: [link, streamType],
            timeout: const Duration(seconds: 60),
          );
          if (res is! List) return;
          for (final item in res.take(200)) {
            if (item is! Map) continue;
            final sm = Map<String, dynamic>.from(item);
            if (sm['drm'] == true || (sm['drm'] is Map && (sm['drm'] as Map).isNotEmpty)) {
              continue;
            }
            final url = sm['link']?.toString() ?? '';
            if (!url.startsWith('http') && !url.startsWith('magnet:')) continue;
            final serverBase = sm['server']?.toString().isNotEmpty == true
                ? sm['server'].toString()
                : (source.name ?? 'Server');
            final title = (multiWay && label.isNotEmpty)
                ? '$serverBase · $label'
                : serverBase;
            final rawQuality = sm['quality']?.toString() ?? '';
            final quality = rawQuality.isNotEmpty ? rawQuality : 'Auto';
            final rawHeaders = sm['headers'];
            final headers = rawHeaders is Map
                ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
                : null;
            final subs = <Track>[];
            final seenSubs = <String>{};
            if (sm['subtitles'] is List) {
              for (final s in sm['subtitles'] as List) {
                if (s is! Map) continue;
                final uri = s['uri']?.toString() ?? '';
                if (!uri.startsWith('http') || !seenSubs.add(uri)) continue;
                subs.add(Track(
                  file: uri,
                  label: s['title']?.toString() ??
                      s['language']?.toString() ??
                      'Subtitle',
                ));
              }
            }
            videos.add(Video(
              url,
              quality,
              url,
              headers: headers,
              subtitles: subs,
              extraData: {'server': title, 'type': sm['type']?.toString() ?? ''},
            ));
          }
        } catch (e) {
          errors.add(e.toString());
        }
      }));
    }

    if (videos.isEmpty && errors.isNotEmpty) {
      throw Exception(errors.first);
    }
    return HlsAudioFixer.restoreMasterPlaylists(videos);
  }

  @override
  Future<List<dynamic>> getFilterList() async {
    final res = await VegaRuntime.call(source: source, method: 'catalog');
    if (res is! Map) return [];
    final out = <Map<String, dynamic>>[];
    final genres = res['genres'];
    if (genres is List && genres.isNotEmpty) {
      out.add({
        'type': 'Select',
        'name': 'Genre',
        'state': 0,
        'values': [
          {'name': 'All', 'value': ''},
          for (final g in genres.whereType<Map>())
            {
              'name': g['title']?.toString() ?? '',
              'value': g['filter']?.toString() ?? '',
            },
        ],
      });
    }
    return out;
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async => null;

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async {
    final res = await VegaRuntime.call(
      source: source,
      method: 'settings',
      timeout: const Duration(seconds: 30),
    );
    if (res is! List) return [];
    final prefs = <SourcePreference>[];
    for (final item in res.whereType<Map>()) {
      final m = Map<String, dynamic>.from(item);
      final key = m['key']?.toString() ?? '';
      if (key.isEmpty) continue;
      final type = m['type']?.toString() ?? 'text';
      final title = m['title']?.toString() ?? m['label']?.toString() ?? key;
      final summary = m['summary']?.toString() ?? m['description']?.toString() ?? '';
      if (type == 'switch' || type == 'toggle' || type == 'boolean') {
        prefs.add(SourcePreference(
          key: key,
          switchPreferenceCompat: SwitchPreferenceCompat(
            title: title,
            summary: summary,
            value: m['value'] == true,
          ),
        ));
      } else if (type == 'list' || type == 'select') {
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
      } else if (type == 'multi' || type == 'multiselect') {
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
    await VegaRuntime.call(
      source: source,
      method: 'setting',
      args: [pref.key, value],
      timeout: const Duration(seconds: 30),
    );
    return true;
  }
}
