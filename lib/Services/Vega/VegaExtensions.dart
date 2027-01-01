import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/Source.dart';
import '../../Network/SharedHttpClient.dart';
import '../../Settings/KvStore.dart';
import 'Models/VegaSource.dart';
import 'VegaRuntime.dart';
import 'VegaSourceMethods.dart';

class VegaExtensions extends Extension {
  static const String _installedIdsKey = 'vega_installed_ids';
  static const List<String> _neededModules = ['posts', 'meta', 'stream', 'catalog'];
  static const List<String> _optionalModules = ['episodes', 'settings'];

  @override
  String get id => 'vega';

  @override
  String get name => 'Vega';

  @override
  String get icon => 'https://raw.githubusercontent.com/Zenda-Cross/vega-providers/main/icon.png';

  @override
  bool get supportsAnime => true;

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => false;

  @override
  SourceMethods createSourceMethods(Source source) => VegaSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) => VegaSource.fromJson(json);

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.anime) return;
    await saveRepo(Repo(url: repoUrl, managerId: canonicalId), type);
    await fetchAnimeExtensions();
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.anime) return;
    await deletePersistedRepo(repoUrl, type);
    purgeRepoFromAvailable(repoUrl, type);
  }

  Future<String> _getBaseDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docDir.path, 'vega_providers'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }

  static String normalizeManifestUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    final noQuery = trimmed.split('?').first;
    if (noQuery.toLowerCase().endsWith('.json')) return trimmed;
    final ghMatch = RegExp(
      r'^(?:https?://)?github\.com/([^/]+)/([^/?#]+)(?:/(?:tree|blob)/([^/?#]+))?/?$',
    ).firstMatch(trimmed);
    if (ghMatch != null) {
      final owner = ghMatch.group(1)!;
      final repo = ghMatch.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      final branch = ghMatch.group(3) ?? 'main';
      return 'https://raw.githubusercontent.com/$owner/$repo/$branch/manifest.json';
    }
    if (RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(trimmed)) {
      return 'https://raw.githubusercontent.com/$trimmed/vega-providers/main/manifest.json';
    }
    return '${trimmed.replaceAll(RegExp(r'/+$'), '')}/manifest.json';
  }

  static String? _mirrorUrl(String url) {
    final rawMatch = RegExp(
      r'^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/([^/]+)/(.+)$',
    ).firstMatch(url);
    if (rawMatch != null) {
      return 'https://cdn.jsdelivr.net/gh/${rawMatch.group(1)}/${rawMatch.group(2)}@${rawMatch.group(3)}/${rawMatch.group(4)}';
    }
    final cdnMatch = RegExp(
      r'^https://cdn\.jsdelivr\.net/gh/([^/]+)/([^/@]+)@([^/]+)/(.+)$',
    ).firstMatch(url);
    if (cdnMatch != null) {
      return 'https://raw.githubusercontent.com/${cdnMatch.group(1)}/${cdnMatch.group(2)}/${cdnMatch.group(3)}/${cdnMatch.group(4)}';
    }
    return null;
  }

  static Future<http.Response> _getWithMirror(String url) async {
    try {
      final resp = await SharedHttpClient.client.get(Uri.parse(url));
      if (resp.statusCode == 200) return resp;
    } catch (_) {}
    final mirror = _mirrorUrl(url);
    if (mirror != null) {
      return await SharedHttpClient.client.get(Uri.parse(mirror));
    }
    return await SharedHttpClient.client.get(Uri.parse(url));
  }

  static bool isVegaList(dynamic decoded) {
    if (decoded is! List || decoded.isEmpty) return false;
    return decoded.any((e) =>
        e is Map &&
        e['value'] is String &&
        e['display_name'] is String &&
        e['version'] != null);
  }

  static bool _isModule(String text) =>
      text.contains('exports') && !text.trimLeft().startsWith('<');

  static String _mapLang(String? rawType) {
    switch ((rawType ?? '').toLowerCase()) {
      case 'india':
        return 'hi';
      case 'italy':
        return 'it';
      default:
        return 'en';
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    final targetRepos = getReposRx(ItemType.anime).value;
    final out = <Source>[];
    final validName = RegExp(r'^[A-Za-z0-9_.-]+$');

    for (final repo in targetRepos) {
      try {
        final manifestUrl = normalizeManifestUrl(repo.url);
        final resp = await _getWithMirror(manifestUrl);
        if (resp.statusCode != 200) continue;
        final decoded = jsonDecode(resp.body);
        if (!isVegaList(decoded)) continue;

        final baseNoQuery = manifestUrl.split('?').first;
        final slash = baseNoQuery.lastIndexOf('/');
        final base = slash >= 0 ? baseNoQuery.substring(0, slash) : baseNoQuery;

        for (final entry in decoded as List) {
          if (entry is! Map) continue;
          final o = Map<String, dynamic>.from(entry);
          final value = o['value']?.toString().trim() ?? '';
          final displayName = o['display_name']?.toString().trim() ?? '';
          if (value.isEmpty || displayName.isEmpty || !validName.hasMatch(value)) {
            continue;
          }
          if (o['disabled'] == true) continue;

          final rawPath = o['path']?.toString().trim();
          final cleanPath = (rawPath != null && rawPath.isNotEmpty)
              ? rawPath
                  .split('/')
                  .where((seg) => seg.isNotEmpty && seg != '.' && seg != '..')
                  .join('/')
              : 'dist/$value';
          final rawType = o['type']?.toString();
          final isAnime = (rawType ?? '').toLowerCase() == 'anime';

          out.add(VegaSource(
            id: 'vega-$value',
            name: displayName,
            baseUrl: '$base/$cleanPath',
            lang: _mapLang(rawType),
            isNsfw: o['adult'] == true || o['nsfw'] == true,
            iconUrl: o['icon']?.toString(),
            version: o['version']?.toString() ?? '1.0.0',
            repo: repo.url,
            value: value,
            moduleBaseUrl: '$base/$cleanPath',
            tvTypes: isAnime ? const ['Anime', 'AnimeMovie'] : const ['Movie', 'TvSeries'],
          ));
        }
      } catch (e) {
        Logger.log('Vega fetch error (${repo.url}): $e');
      }
    }

    getAvailableRx(ItemType.anime).value = out;
    saveCachedSources(ItemType.anime, out);
  }

  @override
  Future<void> fetchMangaExtensions() async {}

  @override
  Future<void> fetchNovelExtensions() async {}

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds == null || rawIds.isEmpty) {
      getInstalledRx(ItemType.anime).value = [];
      return;
    }
    final list = <Source>[];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      for (final extId in ids) {
        final raw = getVal<String>('vega_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        list.add(VegaSource.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        ));
      }
    } catch (e) {
      Logger.log('Vega fetchInstalled error: $e');
    }
    getInstalledRx(ItemType.anime).value = list;
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {}

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  @override
  Future<void> installSource(Source source) async {
    final s = source is VegaSource ? source : VegaSource.fromJson(source.toJson());
    final moduleBase = s.moduleBaseUrl ?? s.baseUrl ?? '';
    final value = s.value ?? s.id?.replaceFirst('vega-', '') ?? '';
    if (moduleBase.isEmpty || value.isEmpty) {
      throw Exception('Vega module URL missing for ${s.name}');
    }
    final ver = Uri.encodeQueryComponent(s.version ?? '1');

    Future<String?> fetchModule(String modName) async {
      try {
        final resp = await _getWithMirror('$moduleBase/$modName.js?v=$ver');
        if (resp.statusCode == 200 && _isModule(resp.body)) {
          return resp.body;
        }
      } catch (_) {}
      return null;
    }

    final posts = await fetchModule('posts');
    if (posts == null) {
      throw Exception('Required Vega module posts.js failed for ${s.name}');
    }
    final modules = <String, String>{'posts': posts};

    final otherNames = [..._neededModules.where((m) => m != 'posts'), ..._optionalModules];
    final results = await Future.wait(otherNames.map(fetchModule));
    for (var i = 0; i < otherNames.length; i++) {
      final name = otherNames[i];
      final body = results[i];
      if (body == null) {
        if (_neededModules.contains(name)) {
          throw Exception('Required Vega module $name.js failed for ${s.name}');
        }
        continue;
      }
      modules[name] = body;
    }

    final tidied = await VegaRuntime.tidy(modules);
    final baseDir = await _getBaseDir();
    final bundleFile = File(p.join(baseDir, '$value.vega'));
    await bundleFile.writeAsString(jsonEncode(tidied));

    final about = await VegaRuntime.call(
      source: s,
      method: 'about',
      timeout: const Duration(seconds: 30),
      overrideModules: tidied,
    );
    if (about == null) {
      if (await bundleFile.exists()) await bundleFile.delete();
      throw Exception('Vega provider ${s.name} failed validation');
    }

    final extId = s.id ?? 'vega-$value';
    final installed = VegaSource.fromJson(s.toJson())
      ..id = extId
      ..bundlePath = bundleFile.path
      ..hasSettings = (about is Map && about['settings'] == true)
      ..hasSearch = (about is Map ? about['search'] != false : true);

    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }
    if (!ids.contains(extId)) ids.add(extId);
    await KvStore.set(_installedIdsKey, jsonEncode(ids));
    await KvStore.set('vega_ext_$extId', jsonEncode(installed.toJson()));

    await fetchInstalledAnimeExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id ?? '';
    if (extId.isEmpty) return;

    final raw = getVal<String>('vega_ext_$extId');
    if (raw != null && raw.isNotEmpty) {
      try {
        final src = VegaSource.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
        if (src.bundlePath != null && src.bundlePath!.isNotEmpty) {
          final f = File(src.bundlePath!);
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
    await KvStore.remove('vega_ext_$extId');

    await fetchInstalledAnimeExtensions();
  }

  @override
  Future<void> updateSource(Source source) => installSource(source);
}
