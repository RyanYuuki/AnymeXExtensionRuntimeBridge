import 'dart:async';
import 'dart:convert';
import 'package:get/get.dart';
import '../../AddonManager.dart';
import '../../Engines/TorrentEngine/TorrServerAddon.dart';
import '../../Engines/TorrentEngine/TorrServerController.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/XEpisode.dart';
import '../../Models/XMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import 'Models/StremioManifest.dart';
import 'Models/StremioMeta.dart';
import 'Models/StremioStream.dart';
import '../Debrid/DebridResolverService.dart';
import 'StremioConfigManager.dart';
import 'StremioHttpClient.dart';
import 'StremioSubtitleResolver.dart';

class StremioSourceMethods extends SourceMethods {
  final Source _source;
  StremioManifest manifest;
  final List<StremioManifest> Function()? allInstalledManifests;
  final Future<StremioManifest?> Function(String newManifestUrl)? onReconfigure;

  static const String cinemetaBaseUrl = 'https://v3-cinemeta.strem.io';

  StremioSourceMethods(
    this._source,
    this.manifest, {
    this.allInstalledManifests,
    this.onReconfigure,
  });

  @override
  Source get source => _source;

  TorrServerController? _resolveTorrServer() {
    try {
      if (Get.isRegistered<AddonManager>()) {
        final addonManager = Get.find<AddonManager>();
        final torrAddon = addonManager.byId('torrserver');
        if (torrAddon is TorrServerAddon) {
          return torrAddon.controller;
        }
      }
    } catch (_) {}
    return null;
  }

  String _resolveMediaType() {
    final typeIndex = source.itemType?.index ?? 0;
    if (typeIndex == ItemType.anime.index) {
      if (manifest.types.contains('anime')) return 'anime';
      if (manifest.types.contains('series')) return 'series';
      if (manifest.types.contains('tv')) return 'tv';
      if (manifest.types.contains('movie')) return 'movie';
    }
    if (manifest.types.contains('series')) return 'series';
    if (manifest.types.contains('movie')) return 'movie';
    if (manifest.types.contains('tv')) return 'tv';
    return manifest.types.isNotEmpty ? manifest.types.first : 'movie';
  }

  StremioManifestCatalog? _findCatalog({bool forSearch = false, String? preferredType}) {
    final targetType = preferredType ?? _resolveMediaType();

    if (forSearch) {
      final matching = manifest.catalogs.where((c) => c.supportsSearch && c.type == targetType);
      if (matching.isNotEmpty) return matching.first;
      final anySearch = manifest.catalogs.where((c) => c.supportsSearch);
      if (anySearch.isNotEmpty) return anySearch.first;
    }

    final feedCatalogs = manifest.catalogs.where((c) => !c.requiresSearch);
    final typed = feedCatalogs.where((c) => c.type == targetType);
    if (typed.isNotEmpty) return typed.first;

    if (feedCatalogs.isNotEmpty) return feedCatalogs.first;
    return manifest.catalogs.isNotEmpty ? manifest.catalogs.first : null;
  }

  String? _defaultGenreForCatalog(StremioManifestCatalog? catalog) {
    if (catalog == null) return null;
    final genreProp = catalog.extraFor('genre');
    if (genreProp != null && genreProp.isRequired && genreProp.options.isNotEmpty) {
      return genreProp.options.first;
    }
    return null;
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    try {
      final catalog = _findCatalog();
      if (catalog != null && page > 1 && !catalog.supportsSkip) {
        return Pages(list: [], hasNextPage: false);
      }
      final targetType = _resolveMediaType();
      final baseUrl = catalog != null ? manifest.transportUrl : cinemetaBaseUrl;
      final cType = catalog != null ? catalog.type : targetType;
      final cId = catalog != null ? catalog.id : 'top';

      final skip = (page - 1) * 100;
      final url = StremioHttpClient.buildCatalogUrl(
        baseUrl,
        cType,
        cId,
        genre: _defaultGenreForCatalog(catalog),
        skip: skip > 0 ? skip : null,
      );

      final response = await StremioHttpClient.get(url);
      final decoded = jsonDecode(response);

      final rawMetas = decoded is Map
          ? (decoded['metas'] as List? ?? decoded['metasDetailed'] as List? ?? [])
          : [];

      final list = rawMetas
          .whereType<Map>()
          .map((m) => StremioMetaPreview.fromJson(Map<String, dynamic>.from(m)).toXMedia())
          .toList();

      final hasNextPage = list.length >= 100;
      return Pages(list: list, hasNextPage: hasNextPage);
    } catch (e) {
      Logger.log('getPopular failed for ${manifest.name}: $e');
      return Pages(list: [], hasNextPage: false);
    }
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    try {
      final feedCatalogs = manifest.catalogs.where((c) => !c.requiresSearch).toList();
      final catalog = feedCatalogs.length > 1 ? feedCatalogs[1] : _findCatalog();
      if (catalog != null && page > 1 && !catalog.supportsSkip) {
        return Pages(list: [], hasNextPage: false);
      }
      final targetType = _resolveMediaType();
      final baseUrl = catalog != null ? manifest.transportUrl : cinemetaBaseUrl;
      final cType = catalog != null ? catalog.type : targetType;
      final cId = catalog != null ? catalog.id : 'year';

      final skip = (page - 1) * 100;
      final url = StremioHttpClient.buildCatalogUrl(
        baseUrl,
        cType,
        cId,
        genre: _defaultGenreForCatalog(catalog),
        skip: skip > 0 ? skip : null,
      );

      final response = await StremioHttpClient.get(url);
      final decoded = jsonDecode(response);

      final rawMetas = decoded is Map
          ? (decoded['metas'] as List? ?? decoded['metasDetailed'] as List? ?? [])
          : [];

      final list = rawMetas
          .whereType<Map>()
          .map((m) => StremioMetaPreview.fromJson(Map<String, dynamic>.from(m)).toXMedia())
          .toList();

      final hasNextPage = list.length >= 100;
      return Pages(list: list, hasNextPage: hasNextPage);
    } catch (e) {
      Logger.log('getLatestUpdates failed for ${manifest.name}: $e');
      return Pages(list: [], hasNextPage: false);
    }
  }

  @override
  Future<Pages> search(
    String query,
    int page,
    List<dynamic> filters, {
    SourceParams? parameters,
  }) async {
    try {
      final catalog = _findCatalog(forSearch: true);
      if (catalog != null && page > 1 && !catalog.supportsSkip) {
        return Pages(list: [], hasNextPage: false);
      }
      final targetType = _resolveMediaType();
      final baseUrl = catalog != null ? manifest.transportUrl : cinemetaBaseUrl;
      final cType = catalog != null ? catalog.type : targetType;
      final cId = catalog != null ? catalog.id : 'top';

      String? selectedGenre;
      for (final f in filters) {
        if (f is Map && f.containsKey('genre')) {
          selectedGenre = f['genre']?.toString();
        }
      }
      selectedGenre ??= _defaultGenreForCatalog(catalog);

      final skip = (page - 1) * 100;
      final url = StremioHttpClient.buildCatalogUrl(
        baseUrl,
        cType,
        cId,
        search: query.isNotEmpty ? query : null,
        genre: selectedGenre,
        skip: skip > 0 ? skip : null,
      );

      final response = await StremioHttpClient.get(url);
      final decoded = jsonDecode(response);

      final rawMetas = decoded is Map
          ? (decoded['metas'] as List? ?? decoded['metasDetailed'] as List? ?? [])
          : [];

      final list = rawMetas
          .whereType<Map>()
          .map((m) => StremioMetaPreview.fromJson(Map<String, dynamic>.from(m)).toXMedia())
          .toList();

      final hasNextPage = list.length >= 100;
      return Pages(list: list, hasNextPage: hasNextPage);
    } catch (e) {
      Logger.log('search failed for ${manifest.name}: $e');
      return Pages(list: [], hasNextPage: false);
    }
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final mediaId = media.url ?? '';
    if (mediaId.isEmpty) return media;

    final type = _resolveMediaType();
    try {
      String? response;
      final candidates = <String>[];

      if (manifest.supportsResource('meta', type, mediaId)) {
        candidates.add(manifest.transportUrl);
      }
      if (allInstalledManifests != null) {
        for (final other in allInstalledManifests!()) {
          if (other.transportUrl != manifest.transportUrl &&
              other.supportsResource('meta', type, mediaId)) {
            candidates.add(other.transportUrl);
          }
        }
      }
      if (!candidates.contains(cinemetaBaseUrl)) {
        candidates.add(cinemetaBaseUrl);
      }

      for (final baseUrl in candidates) {
        try {
          final url = StremioHttpClient.buildMetaUrl(baseUrl, type, mediaId);
          final res = await StremioHttpClient.get(url);
          final decoded = jsonDecode(res);
          if (decoded is Map && decoded['meta'] is Map) {
            response = res;
            break;
          }
        } catch (_) {}
      }

      if (response == null) return media;
      final decoded = jsonDecode(response);
      if (decoded is Map<String, dynamic>) {
        final detail = StremioMetaDetail.fromJson(decoded);
        return detail.toXMedia();
      }
    } catch (e) {
      Logger.log('getDetail failed for ${manifest.name} ($mediaId): $e');
    }
    return media;
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode, {SourceParams? parameters}) async {
    return [];
  }

  @override
  Future<List<Video>> getVideoList(XEpisode episode, {SourceParams? parameters}) async {
    final videoId = episode.url ?? '';
    if (videoId.isEmpty) return [];

    final type = _resolveMediaType();
    final torrServer = _resolveTorrServer();
    final streamItems = <StreamItem>[];

    final inlineRaw = episode.sortMap?['inlineStreams'];
    if (inlineRaw != null && inlineRaw.isNotEmpty) {
      try {
        final decodedInline = jsonDecode(inlineRaw);
        if (decodedInline is List) {
          for (final m in decodedInline.whereType<Map>()) {
            streamItems.add(StreamItem.fromJson(
              Map<String, dynamic>.from(m),
              addonName: manifest.name,
              addonId: manifest.id,
            ));
          }
        }
      } catch (_) {}
    }

    try {
      if (manifest.supportsResource('stream', type, videoId) || streamItems.isEmpty) {
        final url = StremioHttpClient.buildStreamUrl(manifest.transportUrl, type, videoId);
        final response = await StremioHttpClient.get(url);
        final decoded = jsonDecode(response);

        final rawStreams = decoded is Map ? (decoded['streams'] as List? ?? []) : [];
        for (final m in rawStreams.whereType<Map>()) {
          streamItems.add(StreamItem.fromJson(
            Map<String, dynamic>.from(m),
            addonName: manifest.name,
            addonId: manifest.id,
          ));
        }
      }

      if (streamItems.isEmpty) return [];

      StreamBehaviorHints? primaryHints;
      String? primaryStreamUrl;
      for (final item in streamItems) {
        if (item.behaviorHints != null && primaryHints == null) {
          primaryHints = item.behaviorHints;
        }
        if (item.url != null && item.url!.isNotEmpty && primaryStreamUrl == null) {
          primaryStreamUrl = item.url;
        }
        if (primaryHints != null && primaryStreamUrl != null) break;
      }

      final allAddons = allInstalledManifests != null ? allInstalledManifests!() : [manifest];
      final externalSubs = await StremioSubtitleResolver.resolveSubtitles(
        installedAddons: allAddons,
        type: type,
        videoId: videoId,
        behaviorHints: primaryHints,
        streamUrl: primaryStreamUrl,
      );

      final isDebridActive = DebridResolverService.isEnabled();
      final seasonNum = int.tryParse(episode.sortMap?['season'] ?? '');
      final epNum = int.tryParse(episode.episodeNumber);
      final videoList = <Video>[];

      List<Track> mergeSubtitles(List<Track>? inlineSubs) {
        final seen = <String>{};
        final merged = <Track>[];
        for (final t in [...?inlineSubs, ...externalSubs]) {
          final f = t.file;
          if (f != null && f.isNotEmpty && seen.add(f)) {
            merged.add(t);
          }
        }
        return merged;
      }

      for (final item in streamItems) {
        if (isDebridActive && item.infoHash != null && item.infoHash!.isNotEmpty) {
          try {
            final debridLink = await DebridResolverService.resolveTorrent(
              infoHash: item.infoHash!,
              fileIndex: item.fileIdx,
              season: seasonNum,
              episode: epNum,
              name: item.title ?? item.name,
              trackers: item.sources,
            );
            if (debridLink != null) {
              final baseTitle = item.title ?? item.name ?? 'Stream';
              videoList.add(Video(
                '[${debridLink.provider}] $baseTitle',
                debridLink.url,
                item.name ?? 'Default',
                headers: item.behaviorHints?.proxyHeaders?.request,
                subtitles: mergeSubtitles(item.subtitles.map((s) => s.toTrack()).toList()),
                extraData: {
                  'infoHash': item.infoHash,
                  'provider': debridLink.provider,
                  'isDebrid': true,
                  'filename': debridLink.filename ?? item.behaviorHints?.filename,
                  'addonName': item.addonName,
                  'addonId': item.addonId,
                },
              ));
            }
          } catch (e) {
            Logger.log('Debrid resolution failed in Stremio: $e');
          }
        }

        final video = item.toVideo(torrServerController: torrServer);
        final mergedSubs = mergeSubtitles(video.subtitles);
        if (mergedSubs.isNotEmpty) {
          video.subtitles = mergedSubs;
        }
        videoList.add(video);
      }

      return videoList;
    } catch (e) {
      Logger.log('getVideoList failed for ${manifest.name} ($videoId): $e');
      return [];
    }
  }

  @override
  Stream<Video>? getVideoListStream(XEpisode episode, {SourceParams? parameters}) async* {
    final videos = await getVideoList(episode, parameters: parameters);
    for (final v in videos) {
      yield v;
    }
  }

  @override
  Future<List<dynamic>> getFilterList() async {
    final filters = <dynamic>[];
    for (final cat in manifest.catalogs) {
      for (final ex in cat.extra) {
        if (ex.name == 'genre' && ex.options.isNotEmpty) {
          filters.add({
            'type': 'select',
            'name': 'genre',
            'title': 'Genre',
            'options': ex.options,
          });
        }
      }
    }
    return filters;
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId, {SourceParams? parameters}) async {
    return null;
  }

  @override
  Future<List<SourcePreference>> getPreference() async {
    final currentConfig =
        StremioConfigManager.extractConfigFromUrl(manifest.transportUrl) ?? {};

    return manifest.config.map((cfg) {
      final currentVal = currentConfig.containsKey(cfg.key)
          ? currentConfig[cfg.key]
          : cfg.defaultValue;
      final lowerType = cfg.type.toLowerCase();

      if (lowerType == 'select' && cfg.options.isNotEmpty) {
        return SourcePreference(
          key: cfg.key,
          type: cfg.type,
          listPreference: ListPreference(
            title: cfg.title ?? cfg.key,
            summary: currentVal?.toString() ?? '',
            entries: cfg.options,
            entryValues: cfg.options,
            value: currentVal?.toString() ?? cfg.options.first,
          ),
        );
      } else if (lowerType == 'checkbox' || lowerType == 'boolean') {
        return SourcePreference(
          key: cfg.key,
          type: cfg.type,
          checkBoxPreference: CheckBoxPreference(
            title: cfg.title ?? cfg.key,
            summary: '',
            value: currentVal == true || currentVal?.toString().toLowerCase() == 'true',
          ),
        );
      } else {
        return SourcePreference(
          key: cfg.key,
          type: cfg.type,
          editTextPreference: EditTextPreference(
            title: cfg.title ?? cfg.key,
            summary: currentVal?.toString() ?? '',
            value: currentVal?.toString() ?? '',
          ),
        );
      }
    }).toList();
  }

  String _unconfiguredManifestUrl(String url) {
    final normalized = StremioHttpClient.normalizeManifestUrl(url);
    final existing = StremioConfigManager.extractConfigFromUrl(normalized);
    if (existing == null) return normalized;
    final querySplit = normalized.split('?');
    final query = querySplit.length > 1 ? '?${querySplit[1]}' : '';
    final withoutManifest =
        querySplit.first.replaceAll(RegExp(r'/manifest\.json$', caseSensitive: false), '');
    final lastSlash = withoutManifest.lastIndexOf('/');
    if (lastSlash <= 0) return normalized;
    final base = withoutManifest.substring(0, lastSlash);
    return '$base/manifest.json$query';
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    if (pref.key == null || pref.key!.isEmpty) return false;
    try {
      final config = Map<String, dynamic>.from(
        StremioConfigManager.extractConfigFromUrl(manifest.transportUrl) ?? {},
      );
      config[pref.key!] = value;
      final baseManifestUrl = _unconfiguredManifestUrl(manifest.transportUrl);
      final newManifestUrl = StremioConfigManager.encodeConfiguredManifestUrl(
        baseManifestUrl,
        config,
      );
      if (onReconfigure != null) {
        final updated = await onReconfigure!(newManifestUrl);
        if (updated != null) {
          manifest = updated;
          return true;
        }
        return false;
      }
      return true;
    } catch (e) {
      Logger.log('Stremio setPreference failed for ${manifest.name}: $e');
      return false;
    }
  }
}
