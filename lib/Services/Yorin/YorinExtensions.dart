import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/Source.dart';
import '../../Network/SharedHttpClient.dart';
import '../../Settings/KvStore.dart';
import 'Models/YorinSource.dart';
import 'YorinRuntime.dart';
import 'YorinSourceMethods.dart';

class YorinExtensions extends Extension {
  static const String _installedIdsKey = 'yorin_installed_ids';
  static const List<String> _siblingFiles = ['index.json', 'media.json'];
  static const int _maxMangaApi = 2;
  static const int _maxMediaApi = 1;

  @override
  String get id => 'yorin';

  @override
  String get name => 'Yorin';

  @override
  String get icon => 'https://raw.githubusercontent.com/harold0011/ext-index/main/icon.png';

  @override
  bool get supportsAnime => true;

  @override
  bool get supportsManga => true;

  @override
  bool get supportsNovel => false;

  @override
  SourceMethods createSourceMethods(Source source) => YorinSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) => YorinSource.fromJson(json);

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    await saveRepo(Repo(url: repoUrl, managerId: canonicalId), type);
    if (type == ItemType.anime) {
      await fetchAnimeExtensions();
    } else if (type == ItemType.manga) {
      await fetchMangaExtensions();
    }
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    await deletePersistedRepo(repoUrl, type);
    purgeRepoFromAvailable(repoUrl, type);
  }

  Future<String> _getBaseDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docDir.path, 'yorin_extensions'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }

  static bool isYorinList(dynamic decoded) {
    if (decoded is! List || decoded.isEmpty) return false;
    return decoded.every((e) =>
        e is Map &&
        e['pkg'] is String &&
        (e['pkg'] as String).trim().isNotEmpty &&
        e['file'] is String &&
        (e['file'] as String).trim().isNotEmpty &&
        e['sha256'] is String &&
        (e['sha256'] as String).trim().isNotEmpty &&
        e['name'] is String &&
        (e['name'] as String).trim().isNotEmpty);
  }

  static List<String> _siblingUrls(String url) {
    final noQuery = url.split('?').first;
    final slash = noQuery.lastIndexOf('/');
    if (slash < 0) return [url];
    final file = noQuery.substring(slash + 1);
    if (!_siblingFiles.contains(file)) return [url];
    final dir = noQuery.substring(0, slash);
    return [
      url,
      for (final other in _siblingFiles)
        if (other != file) '$dir/$other',
    ];
  }

  List<YorinSource> _parseEntries(List decoded, String listUrl, ItemType targetType) {
    final noQuery = listUrl.split('?').first;
    final slash = noQuery.lastIndexOf('/');
    final dir = slash >= 0 ? noQuery.substring(0, slash) : noQuery;
    String at(String path) =>
        path.startsWith('http://') || path.startsWith('https://')
            ? path
            : '$dir/${path.replaceFirst(RegExp(r'^/+'), '')}';

    final seen = <String>{};
    final out = <YorinSource>[];
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final o = Map<String, dynamic>.from(raw);
      final pkg = o['pkg']?.toString().trim() ?? '';
      final name = o['name']?.toString().trim() ?? '';
      final file = o['file']?.toString().trim() ?? '';
      final sha = o['sha256']?.toString().trim().toLowerCase() ?? '';
      if (pkg.isEmpty || name.isEmpty || file.isEmpty || sha.isEmpty) continue;

      final isMedia = o['kind']?.toString() == 'media' || o['mediaApi'] != null;
      if (targetType == ItemType.anime && !isMedia) continue;
      if (targetType == ItemType.manga && isMedia) continue;

      if (isMedia) {
        final mediaApi = (o['mediaApi'] as num?)?.toInt() ?? 1;
        if (mediaApi > _maxMediaApi) continue;
      } else {
        final api = (o['api'] as num?)?.toInt() ?? _maxMangaApi;
        if (api > _maxMangaApi) continue;
      }

      final internalId = 'yrn-$pkg';
      if (!seen.add(internalId)) continue;

      final rawLang = o['lang']?.toString().trim().toLowerCase();
      final lang = (rawLang == null || rawLang == 'all' || rawLang == 'multi' || rawLang.isEmpty)
          ? 'en'
          : rawLang;
      final iconPath = o['icon']?.toString().trim();
      final baseUrl = isMedia
          ? (o['baseUrl']?.toString() ?? '')
          : ((o['sources'] is List && (o['sources'] as List).isNotEmpty && (o['sources'] as List).first is Map)
              ? ((o['sources'] as List).first as Map)['baseUrl']?.toString() ?? ''
              : '');

      out.add(YorinSource(
        id: internalId,
        name: name,
        baseUrl: baseUrl,
        lang: lang,
        isNsfw: o['nsfw'] == true,
        iconUrl: iconPath != null && iconPath.isNotEmpty ? at(iconPath) : null,
        version: o['versionName']?.toString() ?? (o['versionCode']?.toString() ?? '1'),
        repo: listUrl,
        itemType: isMedia ? ItemType.anime : ItemType.manga,
        pkg: pkg,
        kind: isMedia ? 'media' : 'manga',
        sha256: sha,
        fileUrl: at(file),
        mediaId: o['id']?.toString(),
        hasSettings: o['hasSettings'] == true,
      ));
    }
    return out;
  }

  Future<void> _fetchForType(ItemType type) async {
    final targetRepos = getReposRx(type).value;
    final allSources = <Source>[];
    final fetchedUrls = <String>{};

    for (final repo in targetRepos) {
      final urls = _siblingUrls(repo.url.trim());
      for (final u in urls) {
        if (!fetchedUrls.add(u)) continue;
        try {
          final resp = await SharedHttpClient.client.get(Uri.parse(u));
          if (resp.statusCode != 200) continue;
          final decoded = jsonDecode(resp.body);
          if (!isYorinList(decoded)) continue;
          allSources.addAll(_parseEntries(decoded as List, u, type));
        } catch (e) {
          Logger.log('Yorin fetch error ($u): $e');
        }
      }
    }

    getAvailableRx(type).value = allSources;
    saveCachedSources(type, allSources);
  }

  @override
  Future<void> fetchAnimeExtensions() => _fetchForType(ItemType.anime);

  @override
  Future<void> fetchMangaExtensions() => _fetchForType(ItemType.manga);

  @override
  Future<void> fetchNovelExtensions() async {}

  Future<void> _fetchInstalledForType(ItemType type) async {
    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds == null || rawIds.isEmpty) {
      getInstalledRx(type).value = [];
      return;
    }
    final list = <Source>[];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      for (final extId in ids) {
        final raw = getVal<String>('yorin_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        final src = YorinSource.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
        if (src.itemType == type) {
          list.add(src);
        }
      }
    } catch (e) {
      Logger.log('Yorin fetchInstalled error: $e');
    }
    getInstalledRx(type).value = list;
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() => _fetchInstalledForType(ItemType.anime);

  @override
  Future<void> fetchInstalledMangaExtensions() => _fetchInstalledForType(ItemType.manga);

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  @override
  Future<void> installSource(Source source) async {
    final s = source is YorinSource ? source : YorinSource.fromJson(source.toJson());
    final fileUrl = s.fileUrl;
    if (fileUrl == null || fileUrl.isEmpty) {
      throw Exception('Yorin extension URL missing for ${s.name}');
    }
    final resp = await SharedHttpClient.client.get(Uri.parse(fileUrl));
    if (resp.statusCode != 200) {
      throw Exception('Failed to download Yorin extension: HTTP ${resp.statusCode}');
    }

    final expectedSha = s.sha256?.toLowerCase() ?? '';
    final actualSha = sha256.convert(resp.bodyBytes).toString().toLowerCase();
    if (expectedSha.isNotEmpty && actualSha != expectedSha) {
      throw Exception('SHA-256 mismatch for ${s.name}');
    }

    final code = utf8.decode(resp.bodyBytes);
    final baseDir = await _getBaseDir();
    final scriptFile = File(p.join(baseDir, '${s.pkg ?? s.id}.js'));
    await scriptFile.writeAsString(code);

    final about = await YorinRuntime.call(
      source: s,
      method: 'about',
      timeout: const Duration(seconds: 30),
      overrideCode: code,
    );

    final installed = YorinSource.fromJson(s.toJson())..scriptPath = scriptFile.path;
    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }

    final expandedSources = <YorinSource>[];
    if (about is Map && about['sources'] is List && (about['sources'] as List).isNotEmpty) {
      final rawSources = (about['sources'] as List).whereType<Map>().toList();
      final nameCounts = <String, int>{};
      for (final rs in rawSources) {
        final n = rs['name']?.toString() ?? '';
        nameCounts[n] = (nameCounts[n] ?? 0) + 1;
      }
      for (final rs in rawSources) {
        final rName = rs['name']?.toString() ?? installed.name ?? '';
        final rLang = rs['lang']?.toString() ?? installed.lang ?? 'en';
        final idx = (rs['index'] as num?)?.toInt() ?? 0;
        final display = ((nameCounts[rName] ?? 0) > 1 && rLang.isNotEmpty)
            ? '$rName (${rLang.toUpperCase()})'
            : rName;
        final subId = rawSources.length == 1
            ? (installed.id ?? 'yrn-${installed.pkg}')
            : '${installed.id ?? 'yrn-${installed.pkg}'}_$idx';
        expandedSources.add(
          YorinSource.fromJson(installed.toJson())
            ..id = subId
            ..name = display
            ..lang = rLang
            ..sourceIndex = idx
            ..supportsLatest = rs['supportsLatest'] != false
            ..hasSettings = about['settings'] == true
            ..hasImageTransform = about['hasImageTransform'] == true,
        );
      }
    } else {
      expandedSources.add(installed);
    }

    for (final es in expandedSources) {
      final extId = es.id ?? '';
      if (extId.isEmpty) continue;
      if (!ids.contains(extId)) ids.add(extId);
      await KvStore.set('yorin_ext_$extId', jsonEncode(es.toJson()));
    }
    await KvStore.set(_installedIdsKey, jsonEncode(ids));

    await fetchInstalledAnimeExtensions();
    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id ?? '';
    if (extId.isEmpty) return;

    final raw = getVal<String>('yorin_ext_$extId');
    if (raw != null && raw.isNotEmpty) {
      try {
        final src = YorinSource.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
        if (src.scriptPath != null && src.scriptPath!.isNotEmpty) {
          final f = File(src.scriptPath!);
          if (await f.exists()) await f.delete();
        }
      } catch (_) {}
    }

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
    await KvStore.remove('yorin_ext_$extId');

    await fetchInstalledAnimeExtensions();
    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> updateSource(Source source) => installSource(source);
}
