import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Mangayomi/http/m_client.dart';

class AidokuExtensions extends Extension {
  final _client = MClient.init();

  static const String _installedIdsKey = 'aidoku_installed_ids';

  @override
  String get id => 'aidoku';

  @override
  String get name => 'Aidoku';

  @override
  String get icon => 'https://aidoku.app/images/icon.png';

  @override
  bool get supportsAnime => false;

  @override
  bool get supportsManga => true;

  @override
  bool get supportsNovel => false;

  @override
  SourceMethods createSourceMethods(Source source) =>
      AidokuSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      AidokuSource.fromJson(json);

  Future<String> _getBaseDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'AnymeX', 'Aidoku'));
    await dir.create(recursive: true);
    return dir.path;
  }

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.manga) return;
    await saveRepo(Repo(url: repoUrl, managerId: canonicalId), type);
    await fetchMangaExtensions();
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.manga) return;
    await deletePersistedRepo(repoUrl, type);
    purgeRepoFromAvailable(repoUrl, type);
  }

  @override
  Future<void> fetchAnimeExtensions() async {}

  @override
  Future<void> fetchNovelExtensions() async {}

  @override
  Future<void> fetchInstalledAnimeExtensions() async {}

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds == null || rawIds.isEmpty) {
      getInstalledRx(ItemType.manga).value = [];
      return;
    }

    final list = <AidokuSource>[];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      for (final extId in ids) {
        final raw = getVal<String>('aidoku_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        list.add(AidokuSource.fromJson(
            Map<String, dynamic>.from(jsonDecode(raw) as Map)));
      }
    } catch (e) {
      Logger.log('Aidoku fetchInstalledMangaExtensions error: $e');
    }

    getInstalledRx(ItemType.manga).value = list;
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  @override
  Future<void> fetchMangaExtensions() async {
    final targetRepos = getReposRx(ItemType.manga).value;
    final List<Source> allSources = [];

    for (final repo in targetRepos) {
      try {
        final rawUrl = repo.url.trim();
        final noQuery = rawUrl.split('?').first;
        final indexUrl = noQuery.toLowerCase().endsWith('.json')
            ? rawUrl
            : tachiyomiIndexUrl(rawUrl);
        final response = await _client.get(Uri.parse(indexUrl));
        if (response.statusCode != 200) continue;

        final decoded = jsonDecode(response.body);
        final baseNoQuery = rawUrl.split('?').first;
        final baseUrl = baseNoQuery.endsWith('.json')
            ? baseNoQuery.substring(0, baseNoQuery.lastIndexOf('/'))
            : baseNoQuery.replaceAll(RegExp(r'/+$'), '');

        String resolveUrl(String raw) {
          final trimmed = raw.trim();
          if (trimmed.isEmpty) return '';
          if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
            return trimmed;
          }
          final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
          final cleanPath = trimmed.replaceAll(RegExp(r'^/+'), '');
          return '$cleanBase/$cleanPath';
        }

        final entries = decoded is List
            ? decoded
            : (decoded is Map && decoded['sources'] is List
                ? decoded['sources'] as List
                : <dynamic>[]);

        for (final entry in entries) {
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);
          final extId = map['id']?.toString() ?? '';
          final file = map['file']?.toString() ?? '';
          final rawDownload = map['downloadURL']?.toString() ?? '';
          final downloadUrl = resolveUrl(
            rawDownload.isNotEmpty ? rawDownload : file,
          );
          final rawIcon = map['iconURL']?.toString() ?? map['icon']?.toString() ?? '';
          final iconUrl = resolveUrl(rawIcon);
          final langs = map['languages'];
          final lang = map['lang']?.toString() ??
              (langs is List && langs.isNotEmpty ? langs.first.toString() : 'en');
          final contentRating = map['contentRating'];
          final isNsfw = (contentRating is num && contentRating >= 2) ||
              (map['nsfw'] is num && (map['nsfw'] as num) >= 2) ||
              map['nsfw'] == true;

          allSources.add(
            AidokuSource(
              id: extId,
              name: map['name']?.toString() ?? extId,
              baseUrl: map['baseURL']?.toString() ?? '',
              lang: lang,
              isNsfw: isNsfw,
              iconUrl: iconUrl,
              version: map['version']?.toString() ?? '1',
              aixUrl: downloadUrl,
              repo: repo.url,
              managerId: id,
              itemType: ItemType.manga,
            ),
          );
        }
      } catch (e) {
        Logger.log('Aidoku fetchMangaExtensions error: $e');
      }
    }

    getAvailableRx(ItemType.manga).value = allSources;
    saveCachedSources(ItemType.manga, allSources);
  }

  @override
  Future<void> installSource(Source source) async {
    final s = source is AidokuSource
        ? source
        : AidokuSource.fromJson(source.toJson());
    final aixUrl = s.aixUrl;
    if (aixUrl == null || aixUrl.isEmpty) {
      throw Exception('Aidoku .aix URL is missing for ${s.name}');
    }

    final resp = await _client.get(Uri.parse(aixUrl));
    if (resp.statusCode != 200) {
      throw Exception('Failed to download .aix: HTTP ${resp.statusCode}');
    }

    final archive = ZipDecoder().decodeBytes(resp.bodyBytes);
    ArchiveFile? wasmEntry;
    ArchiveFile? jsonEntry;
    ArchiveFile? filtersEntry;
    ArchiveFile? settingsEntry;

    for (final file in archive) {
      if (!file.isFile) continue;
      final lower = file.name.toLowerCase();
      if (lower.endsWith('main.wasm')) {
        wasmEntry = file;
      } else if (lower.endsWith('source.json')) {
        jsonEntry = file;
      } else if (lower.endsWith('filters.json')) {
        filtersEntry = file;
      } else if (lower.endsWith('settings.json')) {
        settingsEntry = file;
      }
    }

    if (wasmEntry == null) {
      throw Exception('Invalid .aix package: main.wasm not found');
    }

    Map<String, dynamic>? parsedSourceJson;
    if (jsonEntry != null) {
      try {
        parsedSourceJson = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(jsonEntry.content as List<int>)) as Map,
        );
      } catch (_) {}
    }

    final info = parsedSourceJson?['info'] is Map
        ? Map<String, dynamic>.from(parsedSourceJson!['info'] as Map)
        : <String, dynamic>{};
    final extId = info['id']?.toString() ?? s.id ?? 'aidoku_source';

    final baseDir = await _getBaseDir();
    final extDir = Directory(p.join(baseDir, extId));
    await extDir.create(recursive: true);

    final wasmFile = File(p.join(extDir.path, 'main.wasm'));
    await wasmFile.writeAsBytes(wasmEntry.content as List<int>);
    if (filtersEntry != null) {
      await File(p.join(extDir.path, 'filters.json'))
          .writeAsBytes(filtersEntry.content as List<int>);
    }
    if (settingsEntry != null) {
      await File(p.join(extDir.path, 'settings.json'))
          .writeAsBytes(settingsEntry.content as List<int>);
    }

    final rawListings = parsedSourceJson?['listings'];
    final listings = rawListings is List
        ? rawListings
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : null;

    final infoUrls = info['urls'];
    final infoLangs = info['languages'];
    final resolvedBaseUrl = info['url']?.toString() ??
        (infoUrls is List && infoUrls.isNotEmpty
            ? infoUrls.first.toString()
            : s.baseUrl);
    final resolvedLang = info['lang']?.toString() ??
        (infoLangs is List && infoLangs.isNotEmpty
            ? infoLangs.first.toString()
            : s.lang);

    final installed = AidokuSource(
      id: extId,
      name: info['name']?.toString() ?? s.name,
      baseUrl: resolvedBaseUrl,
      lang: resolvedLang,
      isNsfw: s.isNsfw,
      iconUrl: s.iconUrl,
      version: info['version']?.toString() ?? s.version,
      aixUrl: s.aixUrl,
      repo: s.repo,
      managerId: id,
      wasmPath: wasmFile.path,
      sourceJson: parsedSourceJson,
      listings: listings,
      itemType: ItemType.manga,
    );

    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }
    if (!ids.contains(extId)) {
      ids.add(extId);
      await KvStore.set(_installedIdsKey, jsonEncode(ids));
    }
    await KvStore.set('aidoku_ext_$extId', jsonEncode(installed.toJson()));

    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id ?? '';
    if (extId.isEmpty) return;

    try {
      final baseDir = await _getBaseDir();
      final extDir = Directory(p.join(baseDir, extId));
      if (await extDir.exists()) {
        await extDir.delete(recursive: true);
      }
    } catch (_) {}

    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        final ids = (jsonDecode(rawIds) as List)
            .map((e) => e.toString())
            .where((e) => e != extId)
            .toList();
        await KvStore.set(_installedIdsKey, jsonEncode(ids));
      } catch (_) {}
    }
    await KvStore.remove('aidoku_ext_$extId');

    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Set<String> get schemes => const {'aidoku'};

  @override
  void handleSchemes(Uri uri) {
    final repoUrl = uri.queryParameters['url']?.trim();
    if (repoUrl != null && repoUrl.isNotEmpty) {
      unawaited(addRepo(repoUrl, ItemType.manga));
    }
  }
}
