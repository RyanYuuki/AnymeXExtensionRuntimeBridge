import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Mangayomi/http/m_client.dart';

class ShosetsuExtensions extends Extension {
  final _client = MClient.init();

  static const String _installedIdsKey = 'shosetsu_installed_ids';
  static const platform = MethodChannel('shosetsuExtensionBridge');

  @override
  String get id => 'shosetsu';

  @override
  String get name => 'Shosetsu';

  @override
  String get icon =>
      'https://raw.githubusercontent.com/shosetsuorg/shosetsu/development/android/src/main/res/mipmap-xxxhdpi/ic_launcher.png';

  @override
  bool get supportsAnime => false;

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => true;

  @override
  bool get requiresPlugin => true;

  @override
  SourceMethods createSourceMethods(Source source) =>
      ShosetsuSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      ShosetsuSource.fromJson(json);

  Future<String> _getLibDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'AnymeX', 'Shosetsu', 'lib'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<void> _loadIntoRuntime(ShosetsuSource src) async {
    final code = src.luaCode ?? getVal<String>('shosetsu_lua_${src.id}');
    if (code == null || code.isEmpty) return;
    final libDir = src.libDir ?? await _getLibDir();
    final args = {
      'id': src.id ?? '',
      'luaCode': code,
      'libDir': libDir,
    };
    if (Platform.isAndroid) {
      await platform.invokeMethod('loadExtension', args);
    } else {
      await BridgeDispatcher().invokeMethod('shosetsuLoadExtension', args);
    }
  }

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.novel) return;
    final rx = getReposRx(type);
    if (!rx.value.any((r) => r.url == repoUrl)) {
      rx.value = [...rx.value, Repo(url: repoUrl, managerId: id)];
    }
    await fetchNovelExtensions();
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.novel) return;
    final rx = getReposRx(type);
    rx.value = rx.value.where((r) => r.url != repoUrl).toList();
    purgeRepoFromAvailable(repoUrl, type);
  }

  @override
  Future<void> fetchAnimeExtensions() async {}

  @override
  Future<void> fetchMangaExtensions() async {}

  @override
  Future<void> fetchInstalledAnimeExtensions() async {}

  @override
  Future<void> fetchInstalledMangaExtensions() async {}

  @override
  Future<void> fetchInstalledNovelExtensions() async {
    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds == null || rawIds.isEmpty) {
      getInstalledRx(ItemType.novel).value = [];
      return;
    }

    final list = <ShosetsuSource>[];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      for (final extId in ids) {
        final raw = getVal<String>('shosetsu_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        final src = ShosetsuSource.fromJson(
            Map<String, dynamic>.from(jsonDecode(raw) as Map));
        try {
          await _loadIntoRuntime(src);
        } catch (e) {
          Logger.log('Shosetsu failed to load ${src.id}: $e');
        }
        list.add(src);
      }
    } catch (e) {
      Logger.log('Shosetsu fetchInstalledNovelExtensions error: $e');
    }

    getInstalledRx(ItemType.novel).value = list;
  }

  @override
  Future<void> fetchNovelExtensions() async {
    final targetRepos = getReposRx(ItemType.novel).value;
    final List<Source> allSources = [];

    for (final repo in targetRepos) {
      try {
        final rawUrl = repo.url.trim();
        final indexUrl = rawUrl.endsWith('.json')
            ? rawUrl
            : '${rawUrl.replaceAll(RegExp(r'/+$'), '')}/index.json';
        final response = await _client.get(Uri.parse(indexUrl));
        if (response.statusCode != 200) continue;

        final decoded = jsonDecode(response.body);
        if (decoded is! Map) continue;

        final baseUrl = rawUrl.endsWith('.json')
            ? rawUrl.substring(0, rawUrl.lastIndexOf('/'))
            : rawUrl.replaceAll(RegExp(r'/+$'), '');

        final scripts = decoded['scripts'];
        if (scripts is! List) continue;

        for (final entry in scripts) {
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);
          final extId = map['id']?.toString() ?? '';
          final fileName = map['fileName']?.toString() ?? '';
          final lang = map['lang']?.toString() ?? 'en';
          final imageUrl = map['imageURL']?.toString() ?? '';
          final iconUrl = imageUrl.startsWith('http')
              ? imageUrl
              : (imageUrl.isNotEmpty ? '$baseUrl/icons/$imageUrl' : '');
          final luaUrl =
              fileName.isNotEmpty ? '$baseUrl/src/$lang/$fileName.lua' : '';

          allSources.add(
            ShosetsuSource(
              id: extId,
              name: map['name']?.toString() ?? extId,
              lang: lang,
              iconUrl: iconUrl,
              version: map['ver']?.toString() ?? '1.0.0',
              repo: repo.url,
              managerId: id,
              fileName: fileName,
              luaUrl: luaUrl,
              itemType: ItemType.novel,
            ),
          );
        }
      } catch (e) {
        Logger.log('Shosetsu fetchNovelExtensions error: $e');
      }
    }

    getAvailableRx(ItemType.novel).value = allSources;
    saveCachedSources(ItemType.novel, allSources);
  }

  @override
  Future<void> installSource(Source source) async {
    final s = source is ShosetsuSource
        ? source
        : ShosetsuSource.fromJson(source.toJson());
    final luaUrl = s.luaUrl;
    if (luaUrl == null || luaUrl.isEmpty) {
      throw Exception('Lua script URL is missing for ${s.name}');
    }

    final resp = await _client.get(Uri.parse(luaUrl));
    if (resp.statusCode != 200) {
      throw Exception('Failed to download Lua script: HTTP ${resp.statusCode}');
    }

    final libDir = await _getLibDir();
    final repoUrl = s.repo?.trim() ?? '';
    if (repoUrl.isNotEmpty) {
      try {
        final indexUrl = repoUrl.endsWith('.json')
            ? repoUrl
            : '${repoUrl.replaceAll(RegExp(r'/+$'), '')}/index.json';
        final baseUrl = repoUrl.endsWith('.json')
            ? repoUrl.substring(0, repoUrl.lastIndexOf('/'))
            : repoUrl.replaceAll(RegExp(r'/+$'), '');
        final idxResp = await _client.get(Uri.parse(indexUrl));
        if (idxResp.statusCode == 200) {
          final decoded = jsonDecode(idxResp.body);
          if (decoded is Map && decoded['libraries'] is List) {
            for (final lib in (decoded['libraries'] as List)) {
              if (lib is Map && lib['name'] != null) {
                final libName = lib['name'].toString();
                final libFile = File(p.join(libDir, '$libName.lua'));
                if (!await libFile.exists()) {
                  final libResp =
                      await _client.get(Uri.parse('$baseUrl/lib/$libName.lua'));
                  if (libResp.statusCode == 200) {
                    await libFile.writeAsString(libResp.body);
                  }
                }
              }
            }
          }
        }
      } catch (e) {
        Logger.log('Shosetsu library sync warning: $e');
      }
    }

    s.luaCode = resp.body;
    s.libDir = libDir;
    s.managerId ??= id;
    await _loadIntoRuntime(s);

    final extId = s.id ?? '';
    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }
    if (!ids.contains(extId)) {
      ids.add(extId);
      setVal(_installedIdsKey, jsonEncode(ids));
    }
    setVal('shosetsu_lua_$extId', s.luaCode!);
    setVal('shosetsu_ext_$extId', jsonEncode(s.toJson()));

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id ?? '';
    if (extId.isEmpty) return;

    try {
      if (Platform.isAndroid) {
        await platform.invokeMethod('unloadExtension', {'id': extId});
      } else {
        await BridgeDispatcher()
            .invokeMethod('shosetsuUnloadExtension', {'id': extId});
      }
    } catch (_) {}

    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        final ids = (jsonDecode(rawIds) as List)
            .map((e) => e.toString())
            .where((e) => e != extId)
            .toList();
        setVal(_installedIdsKey, jsonEncode(ids));
      } catch (_) {}
    }
    setVal('shosetsu_lua_$extId', '');
    setVal('shosetsu_ext_$extId', '');

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }
}
