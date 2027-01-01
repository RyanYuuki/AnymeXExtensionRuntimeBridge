import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../Logger.dart';
import '../../Network/SharedHttpClient.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';

List<dynamic> _decodeJsonList(String body) => jsonDecode(body) as List<dynamic>;
Map<String, dynamic> _decodeJsonMap(String body) =>
    jsonDecode(body) as Map<String, dynamic>;
String _encodeCloudStreamMeta(Map<String, dynamic> data) => jsonEncode(data);

String _normalizeName(String? name) {
  if (name == null) return '';
  return name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toLowerCase();
}

class DesktopCloudStreamExtensions extends DesktopExtensionBase {
  @override
  String get id => 'cloudstream-desktop';

  @override
  String get name => 'CloudStream';

  @override
  String get icon => 'https://static.everythingmoe.com/icons/cloudstream.png';

  @override
  bool get supportsNovel => false;

  @override
  bool get supportsManga => false;

  @override
  bool get requiresPlugin => true;

  final Rx<List<Source>> installedAnimeExtensions = Rx([]);
  final Rx<List<Source>> availableAnimeExtensions = Rx([]);

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      CloudStreamSource.fromJson(json);

  @override
  SourceMethods createSourceMethods(Source source) =>
      DesktopCloudStreamSourceMethods(source);

  Future<String> _getExtensionsPath() async {
    return getExtensionsPath('CloudStream');
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    final installed = await _loadInstalled();
    installedAnimeExtensions.value = installed;
    installedAnimeExtensions.refresh();
    Logger.log(
      'AnymeX Bridge: ${installed.length} CloudStream providers loaded via cs3_engine.',
    );

    final raw = getRawAvailableRx(ItemType.anime).value;
    if (raw.isNotEmpty) {
      _applyRawSources(raw);
    }
  }

  void _applyRawSources(List<Source> allAvailable) {
    final installedNames =
        installedAnimeExtensions.value.map((e) => _normalizeName(e.name)).toSet();
    final installedInternalNames = installedAnimeExtensions.value
        .map((e) => (e as CloudStreamSource).internalName)
        .where((name) => name != null)
        .map((name) => _normalizeName(name))
        .toSet();

    availableAnimeExtensions.value = allAvailable.where((s) {
      final source = s as CloudStreamSource;
      final normName = _normalizeName(source.name);
      final normInternalName = _normalizeName(source.internalName);
      return !installedNames.contains(normName) &&
          !installedInternalNames.contains(normName) &&
          !installedNames.contains(normInternalName) &&
          !installedInternalNames.contains(normInternalName);
    }).toList();
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {}

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  Map<String, dynamic>? _readMeta(String keyBase) {
    final norm = _normalizeName(keyBase);
    var metaStr = getVal<String>('desktop_cs_meta_$norm');
    if (metaStr == null || metaStr.isEmpty) {
      metaStr = getVal<String>('desktop_cs_meta_$keyBase');
    }
    if (metaStr == null || metaStr.isEmpty) return null;
    try {
      final decoded = jsonDecode(metaStr);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Future<List<Source>> _loadInstalled() async {
    try {
      final extPath = await _getExtensionsPath();
      final dir = Directory(extPath);
      if (!await dir.exists()) return [];

      final cs3Files = <File>[];
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.cs3')) {
          cs3Files.add(entity);
        }
      }
      cs3Files.sort((a, b) => a.path.compareTo(b.path));

      final parsed = <Source>[];
      for (final file in cs3Files) {
        final stem = p.basenameWithoutExtension(file.path);
        try {
          final loaded = await Cs3IsolatedClient.loadPlugin(file.path);
          final hasSettings = loaded['hasSettings'] == true;
          final pluginVersion = loaded['version']?.toString();
          final rawProviders = loaded['providers'];
          if (rawProviders is! List) continue;

          final pluginMeta = _readMeta(stem);
          for (final item in rawProviders.whereType<Map>()) {
            final pm = Map<String, dynamic>.from(item);
            if (pm['error'] != null) {
              Logger.log('CloudStream provider error in $stem: ${pm['error']}');
              continue;
            }
            final providerName = pm['name']?.toString() ?? '';
            if (providerName.isEmpty) continue;

            Cs3IsolatedClient.registerProviderPlugin(providerName, file.path);
            final meta = _readMeta(providerName) ?? pluginMeta;
            final rawLang =
                pm['lang']?.toString() ?? meta?['language']?.toString();
            final lang =
                (rawLang == null || rawLang.trim().isEmpty) ? 'ALL' : rawLang;

            final source = CloudStreamSource(
              id: providerName,
              name: providerName,
              lang: lang,
              version: meta?['version']?.toString() ?? pluginVersion,
              isNsfw: false,
              baseUrl: pm['mainUrl']?.toString(),
              itemType: ItemType.anime,
              iconUrl: meta?['iconUrl']?.toString() ??
                  'https://raw.githubusercontent.com/recloudstream/cloudstream/master/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
              internalName: stem,
              repo: meta?['repo']?.toString(),
              pluginUrl: meta?['pluginUrl']?.toString(),
              jarUrl: meta?['jarUrl']?.toString(),
              hasSettings: hasSettings,
            );
            source.managerId = id;
            parsed.add(source);
          }
        } catch (e) {
          Logger.log('Failed to load cs3 plugin ${file.path}: $e');
        }
      }
      return parsed;
    } catch (e) {
      Logger.log('Failed to load desktop CloudStream plugins: $e');
      return [];
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    final repos = _loadRepos();

    final repoResults = await Future.wait(
      repos.map((repo) async {
        try {
          final response =
              await SharedHttpClient.client.get(Uri.parse(repo.url));
          if (response.statusCode == 200) {
            final List<dynamic> data =
                await compute(_decodeJsonList, response.body);
            return data
                .map((item) =>
                    CloudStreamSource.fromJson(item..['repo'] = repo.url))
                .toList();
          }
        } catch (e, st) {
          Logger.log('Failed to fetch CloudStream repo ${repo.url}: $e - $st');
        }
        return <CloudStreamSource>[];
      }),
    );
    final allAvailable = repoResults.expand((e) => e).toList();

    if (repos.isNotEmpty && allAvailable.isEmpty) {
      Logger.log(
        'No CloudStream sources fetched from repos. Keeping cached sources.',
      );
      return;
    }

    _applyRawSources(allAvailable);
    getRawAvailableRx(ItemType.anime).value = allAvailable;
    saveCachedSources(ItemType.anime, allAvailable, raw: true);
    saveCachedSources(ItemType.anime, availableAnimeExtensions.value);
  }

  @override
  Future<void> fetchMangaExtensions() async {}

  @override
  Future<void> fetchNovelExtensions() async {}

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    final repos = _loadRepos();

    if (repos.any((r) => r.url == repoUrl)) {
      Logger.log('CloudStream repo already exists: $repoUrl');
      return;
    }

    late final http.Response response;
    try {
      response = await SharedHttpClient.client.get(Uri.parse(repoUrl));
    } catch (e) {
      Logger.log('CloudStream repo unreachable: $repoUrl — $e');
      throw Exception('Failed to reach repo URL: $repoUrl');
    }

    if (response.statusCode != 200) {
      throw Exception('Repo returned status ${response.statusCode}: $repoUrl');
    }

    late final dynamic decoded;
    try {
      decoded = await compute(_decodeJsonMap, response.body);
    } catch (_) {
      try {
        await compute(_decodeJsonList, response.body);
        await saveRepo(
          Repo(url: repoUrl, managerId: canonicalId),
          ItemType.anime,
        );
        await fetchAnimeExtensions();
        return;
      } catch (e) {
        throw Exception('Repo URL does not return valid JSON: $repoUrl — $e');
      }
    }

    if (decoded is Map<String, dynamic> &&
        decoded.containsKey('pluginLists') &&
        decoded['pluginLists'] is List) {
      final pluginLists = (decoded['pluginLists'] as List).cast<String>();
      Logger.log(
        'Detected meta-repo at $repoUrl with ${pluginLists.length} sub-repos',
      );

      for (final subUrl in pluginLists) {
        try {
          await addRepo(subUrl, type);
        } catch (e) {
          Logger.log(
            'Failed to add sub-repo $subUrl from meta-repo $repoUrl: $e',
          );
        }
      }
      return;
    }

    await saveRepo(Repo(url: repoUrl, managerId: canonicalId), ItemType.anime);
    await fetchAnimeExtensions();
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    await deletePersistedRepo(repoUrl, ItemType.anime);
    purgeRepoFromAvailable(repoUrl, type);
  }

  CloudStreamSource? _findRepoMatch(CloudStreamSource source) {
    final normName = _normalizeName(source.name);
    final normInternalName = _normalizeName(source.internalName);
    for (final s in availableAnimeExtensions.value.whereType<CloudStreamSource>()) {
      final sNormName = _normalizeName(s.name);
      final sNormInternalName = _normalizeName(s.internalName);
      if (sNormName == normName ||
          sNormInternalName == normInternalName ||
          (normInternalName.isNotEmpty && sNormName == normInternalName) ||
          (sNormInternalName.isNotEmpty && sNormInternalName == normName)) {
        return s;
      }
    }
    return null;
  }

  @override
  Future<void> installSource(Source source, {String? customPath}) async {
    if (source is! CloudStreamSource) {
      throw Exception('Source is not a CloudStreamSource');
    }

    if (source.pluginUrl == null || source.pluginUrl!.isEmpty) {
      final repoMatch = _findRepoMatch(source);
      if (repoMatch != null) {
        source.pluginUrl ??= repoMatch.pluginUrl;
        source.jarUrl ??= repoMatch.jarUrl;
        source.repo ??= repoMatch.repo;
        source.version ??= repoMatch.version;
        source.versionLast ??= repoMatch.version;
        source.iconUrl ??= repoMatch.iconUrl;
      }
    }

    final pluginUrl = source.pluginUrl;
    final stem = source.internalName ?? source.name ?? 'plugin';
    if ((pluginUrl == null || pluginUrl.isEmpty) &&
        (customPath == null || customPath.isEmpty)) {
      throw Exception(
        'A pluginUrl (.cs3) is required for Desktop cs3_engine installation.',
      );
    }

    try {
      Logger.log('Installing CloudStream plugin via cs3_engine: ${source.name}');
      final extDir = await _getExtensionsPath();
      final finalCs3Path = p.join(extDir, '$stem.cs3');

      if (customPath != null && customPath.isNotEmpty) {
        await File(customPath).copy(finalCs3Path);
      } else {
        final cs3Res = await SharedHttpClient.client.get(Uri.parse(pluginUrl!));
        if (cs3Res.statusCode != 200) {
          throw Exception(
            'Failed to fetch .cs3 from $pluginUrl: HTTP ${cs3Res.statusCode}',
          );
        }
        await File(finalCs3Path).writeAsBytes(cs3Res.bodyBytes);
      }

      final loaded = await Cs3IsolatedClient.loadPlugin(finalCs3Path);
      Logger.log(
        'Successfully installed CloudStream plugin: ${source.name} (${(loaded['providers'] as List?)?.length ?? 0} providers)',
      );

      final metaToSave = {
        'iconUrl': source.iconUrl,
        'language': source.lang,
        'version': source.version ?? loaded['version']?.toString(),
        'versionLast': source.versionLast,
        'pluginUrl': source.pluginUrl,
        'repo': source.repo,
        'jarUrl': source.jarUrl,
        'cs3Path': finalCs3Path,
        'hasSettings': loaded['hasSettings'] == true,
      };
      final encodedMeta = await compute(_encodeCloudStreamMeta, metaToSave);
      final norm = _normalizeName(stem);
      await KvStore.set('desktop_cs_meta_$norm', encodedMeta);
      await KvStore.set('desktop_cs_meta_$stem', encodedMeta);

      availableAnimeExtensions.value = availableAnimeExtensions.value
          .where((e) => e.id != source.id)
          .toList();
      saveCachedSources(ItemType.anime, availableAnimeExtensions.value);

      await fetchInstalledAnimeExtensions();
    } catch (e, s) {
      Logger.log(
        'Error installing desktop CloudStream source ${source.name}: $e - $s',
      );
      rethrow;
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    if (source is! CloudStreamSource) return;
    try {
      Logger.log('Uninstalling Desktop CloudStream plugin: ${source.name}');
      final stem = source.internalName ?? source.name ?? '';
      final dir = await _getExtensionsPath();
      final cs3File = File(p.join(dir, '$stem.cs3'));
      final jarFile = File(p.join(dir, '$stem.jar'));

      try {
        await Cs3IsolatedClient.unloadPlugin(cs3File.path);
      } catch (_) {}

      if (await cs3File.exists()) {
        await cs3File.delete();
        Logger.log('Deleted plugin cs3: ${cs3File.path}');
      }
      if (await jarFile.exists()) {
        await jarFile.delete();
      }

      final norm = _normalizeName(stem);
      await KvStore.remove('desktop_cs_meta_$norm');
      await KvStore.remove('desktop_cs_meta_$stem');

      await fetchInstalledAnimeExtensions();
    } catch (e) {
      Logger.log('Error uninstalling CloudStream source ${source.name}: $e');
      rethrow;
    }
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Future<void> cancelRequest(String token) async {
    await Cs3IsolatedClient.stopLinks(token);
  }

  @override
  Rx<List<Source>> getInstalledRx(ItemType type) {
    if (type == ItemType.anime) return installedAnimeExtensions;
    return Rx([]);
  }

  @override
  Rx<List<Source>> getAvailableRx(ItemType type) {
    if (type == ItemType.anime) return availableAnimeExtensions;
    return Rx([]);
  }

  List<Repo> _loadRepos() => loadRepos(ItemType.anime);

  @override
  Set<String> schemes = {'cloudstreamrepo'};

  @override
  Future<void> handleSchemes(Uri uri) async {
    final urlWithoutScheme =
        uri.toString().replaceFirst('cloudstreamrepo://', '');

    await addRepo(
      urlWithoutScheme.startsWith('http')
          ? urlWithoutScheme
          : 'https://$urlWithoutScheme',
      ItemType.anime,
    );
  }
}
