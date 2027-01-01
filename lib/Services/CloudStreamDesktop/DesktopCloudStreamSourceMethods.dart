import 'dart:async';

import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../../Models/XEpisode.dart';
import '../../Models/XMedia.dart';
import '../CloudStream/Models/CloudStreamSource.dart';
import 'Cs3IsolatedClient.dart';

class DesktopCloudStreamSourceMethods extends SourceMethods {
  @override
  final Source source;
  DesktopCloudStreamSourceMethods(this.source);

  String get _providerName => source.name ?? source.id ?? '';

  Future<String?> _pluginPath() async {
    if (source is CloudStreamSource) {
      return Cs3IsolatedClient.resolveCs3Path(source as CloudStreamSource);
    }
    return Cs3IsolatedClient.pluginPathForProvider(_providerName);
  }

  XMedia _mapSearchItem(Map<String, dynamic> item) {
    final score = item['score'];
    return XMedia(
      title: item['name']?.toString() ?? '',
      url: item['url']?.toString() ?? '',
      cover: item['posterUrl']?.toString() ?? '',
      rating: score is num ? {'score': score.toDouble()} : null,
    );
  }

  static int? _mapShowStatus(String? raw) {
    switch ((raw ?? '').toLowerCase()) {
      case 'ongoing':
        return 0;
      case 'completed':
        return 1;
      case 'paused':
      case 'hiatus':
      case 'onhiatus':
        return 2;
      case 'cancelled':
      case 'canceled':
        return 3;
      default:
        return null;
    }
  }

  static String _formatQuality(Object? rawQuality) {
    if (rawQuality is num) {
      final q = rawQuality.toInt();
      if (q > 0) return '${q}p';
      return 'Auto';
    }
    final s = rawQuality?.toString().trim() ?? '';
    return s.isNotEmpty ? s : 'Auto';
  }

  Video _mapLink(
    Map<String, dynamic> link, {
    List<Track> subtitles = const [],
  }) {
    final rawHeaders = link['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        headers[k.toString()] = v.toString();
      });
    }
    final referer = link['referer']?.toString() ?? '';
    if (referer.isNotEmpty &&
        !headers.keys.any((k) => k.toLowerCase() == 'referer')) {
      headers['Referer'] = referer;
    }

    final audios = <Track>[];
    final rawAudio = link['audio'];
    if (rawAudio is List) {
      for (final a in rawAudio.whereType<Map>()) {
        final audioUrl = a['url']?.toString() ?? '';
        if (audioUrl.isNotEmpty) {
          audios.add(Track(file: audioUrl, label: 'Audio'));
        }
      }
    }

    final url = link['url']?.toString().trim() ?? '';
    final name = link['name']?.toString().trim() ?? '';
    final src = link['source']?.toString().trim() ?? '';
    final title = name.isNotEmpty ? name : (src.isNotEmpty ? src : 'Default');

    return Video(
      title,
      url,
      _formatQuality(link['quality']),
      headers: headers.isNotEmpty ? normalizeHeaders(headers) : null,
      subtitles: subtitles,
      audios: audios,
      extraData: link,
    );
  }

  List<Track> _mapSubtitles(dynamic rawSubs) {
    if (rawSubs is! List) return const [];
    final out = <Track>[];
    for (final s in rawSubs.whereType<Map>()) {
      final url = s['url']?.toString().trim() ?? '';
      if (url.isEmpty) continue;
      out.add(Track(file: url, label: s['lang']?.toString() ?? 'Subtitle'));
    }
    return out;
  }

  Future<Pages> _loadMainPage(int page) async {
    try {
      final pluginPath = await _pluginPath();
      final res = await Cs3IsolatedClient.mainPage(
        provider: _providerName,
        pluginPath: pluginPath,
        page: page,
      );
      final sections = res['sections'];
      final items = <XMedia>[];
      var hasNext = false;
      final seenUrls = <String>{};
      if (sections is List) {
        for (final sec in sections.whereType<Map>()) {
          if (sec['hasNext'] == true) hasNext = true;
          final rawItems = sec['items'];
          if (rawItems is List) {
            for (final item in rawItems.whereType<Map>()) {
              final media = _mapSearchItem(Map<String, dynamic>.from(item));
              final url = media.url ?? '';
              if (url.isNotEmpty && seenUrls.add(url)) {
                items.add(media);
              }
            }
          }
        }
      }
      return Pages(list: items, hasNextPage: hasNext);
    } catch (e) {
      Logger.log('DesktopCloudStreamSourceMethods _loadMainPage error: $e');
      return Pages(list: [], hasNextPage: false);
    }
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) =>
      _loadMainPage(page);

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) =>
      _loadMainPage(page);

  @override
  Future<Pages> search(
    String query,
    int page,
    List<dynamic> filters, {
    SourceParams? parameters,
  }) async {
    if (query.trim().isEmpty) return _loadMainPage(page);
    try {
      final pluginPath = await _pluginPath();
      final res = await Cs3IsolatedClient.search(
        provider: _providerName,
        pluginPath: pluginPath,
        query: query,
        page: page,
      );
      final rawItems = res['items'];
      final items = rawItems is List
          ? rawItems
              .whereType<Map>()
              .map((e) => _mapSearchItem(Map<String, dynamic>.from(e)))
              .toList()
          : <XMedia>[];
      return Pages(list: items, hasNextPage: res['hasNext'] == true);
    } catch (e) {
      Logger.log('DesktopCloudStreamSourceMethods search error: $e');
      return Pages(list: [], hasNextPage: false);
    }
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    try {
      final pluginPath = await _pluginPath();
      final res = await Cs3IsolatedClient.load(
        provider: _providerName,
        pluginPath: pluginPath,
        url: media.url ?? '',
      );

      final episodes = <XEpisode>[];
      final rawEpisodes = res['episodes'];
      if (rawEpisodes is List && rawEpisodes.isNotEmpty) {
        for (var i = 0; i < rawEpisodes.length; i++) {
          final item = rawEpisodes[i];
          if (item is! Map) continue;
          final em = Map<String, dynamic>.from(item);
          final epNum = em['episode']?.toString() ?? (i + 1).toString();
          final season = em['season'];
          final dub = em['dub']?.toString();
          final sortMap = <String, String>{};
          if (season != null) sortMap['season'] = season.toString();
          if (dub != null && dub.isNotEmpty) sortMap['dub'] = dub;
          episodes.add(XEpisode(
            name: em['name']?.toString().isNotEmpty == true
                ? em['name'].toString()
                : 'Episode $epNum',
            url: em['data']?.toString() ?? '',
            episodeNumber: epNum,
            thumbnail: em['posterUrl']?.toString(),
            description: em['description']?.toString(),
            dateUpload: em['date']?.toString(),
            sortMap: sortMap.isNotEmpty ? sortMap : null,
          ));
        }
      } else {
        final dataUrl = res['dataUrl']?.toString() ?? '';
        if (dataUrl.isNotEmpty) {
          episodes.add(XEpisode(
            name: 'Movie',
            url: dataUrl,
            episodeNumber: '1',
          ));
        }
      }

      final trackers = <String, String>{};
      final rawSync = res['syncIds'];
      if (rawSync is Map) {
        rawSync.forEach((k, v) {
          final val = v?.toString() ?? '';
          if (val.isNotEmpty) trackers[k.toString()] = val;
        });
      }

      final rawTags = res['tags'];
      final genre = rawTags is List
          ? rawTags.map((e) => e.toString()).toList()
          : media.genre;
      final score = res['score'];

      return XMedia(
        title: res['name']?.toString().isNotEmpty == true
            ? res['name'].toString()
            : media.title,
        url: res['url']?.toString() ?? media.url,
        cover: res['posterUrl']?.toString().isNotEmpty == true
            ? res['posterUrl'].toString()
            : media.cover,
        banner: res['backgroundPosterUrl']?.toString() ?? media.banner,
        description: res['plot']?.toString() ?? media.description,
        genre: genre,
        status: _mapShowStatus(res['showStatus']?.toString()) ?? media.status,
        rating: score is num ? {'score': score.toDouble()} : media.rating,
        trackers: trackers.isNotEmpty ? trackers : media.trackers,
        episodes: episodes,
      );
    } catch (e) {
      Logger.log('DesktopCloudStreamSourceMethods getDetail error: $e');
      return XMedia(url: media.url, title: media.title);
    }
  }

  @override
  Future<List<Video>> getVideoList(
    XEpisode episode, {
    SourceParams? parameters,
  }) async {
    try {
      final pluginPath = await _pluginPath();
      final res = await Cs3IsolatedClient.loadLinks(
        provider: _providerName,
        pluginPath: pluginPath,
        data: episode.url ?? '',
      );
      final subs = _mapSubtitles(res['subtitles']);
      final rawLinks = res['links'];
      if (rawLinks is! List) return [];
      return rawLinks
          .whereType<Map>()
          .map((e) => _mapLink(Map<String, dynamic>.from(e), subtitles: subs))
          .where((v) => v.url.isNotEmpty)
          .toList();
    } catch (e) {
      Logger.log('DesktopCloudStreamSourceMethods getVideoList error: $e');
      return [];
    }
  }

  @override
  Stream<Video> getVideoListStream(
    XEpisode episode, {
    SourceParams? parameters,
  }) async* {
    final pluginPath = await _pluginPath();
    final tell = 'cs3_${DateTime.now().microsecondsSinceEpoch}';
    final controller = StreamController<Video>();
    final seenUrls = <String>{};
    final subs = <Track>[];

    void onEvent(Map<String, dynamic> ev) {
      if (ev['event'] != 'linkFound' || ev['tell'] != tell) return;
      final rawSub = ev['subtitle'];
      if (rawSub is Map) {
        final subUrl = rawSub['url']?.toString().trim() ?? '';
        if (subUrl.isNotEmpty) {
          subs.add(
            Track(file: subUrl, label: rawSub['lang']?.toString() ?? 'Subtitle'),
          );
        }
      }
      final rawLink = ev['link'];
      if (rawLink is Map && !controller.isClosed) {
        final v = _mapLink(Map<String, dynamic>.from(rawLink), subtitles: List.of(subs));
        if (v.url.isNotEmpty && seenUrls.add(v.url)) {
          controller.add(v);
        }
      }
    }

    Cs3IsolatedClient.addEventListener(onEvent);
    unawaited(() async {
      try {
        final res = await Cs3IsolatedClient.loadLinks(
          provider: _providerName,
          pluginPath: pluginPath,
          data: episode.url ?? '',
          tell: tell,
        );
        final finalSubs = _mapSubtitles(res['subtitles']);
        final rawLinks = res['links'];
        if (rawLinks is List && !controller.isClosed) {
          for (final item in rawLinks.whereType<Map>()) {
            final v = _mapLink(
              Map<String, dynamic>.from(item),
              subtitles: finalSubs.isNotEmpty ? finalSubs : List.of(subs),
            );
            if (v.url.isNotEmpty && seenUrls.add(v.url)) {
              controller.add(v);
            }
          }
        }
      } catch (e) {
        Logger.log('DesktopCloudStreamSourceMethods getVideoListStream error: $e');
      } finally {
        Cs3IsolatedClient.removeEventListener(onEvent);
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }());

    yield* controller.stream;
  }

  @override
  Future<List<PageUrl>> getPageList(
    XEpisode episode, {
    SourceParams? parameters,
  }) async {
    return [];
  }

  @override
  Future<String?> getNovelContent(
    String chapterTitle,
    String chapterId, {
    SourceParams? parameters,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<void> cancelRequest(String token) async {
    await Cs3IsolatedClient.stopLinks(token);
  }

  @override
  Future<List<SourcePreference>> getPreference() async {
    return [];
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    return false;
  }
}
