import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../Logger.dart';
import '../../Models/XEpisode.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Runtime/Bridge/BridgeDispatcher.dart';
import '../../Runtime/DesktopExtensionBase.dart';
import '../Aniyomi/Models/Source.dart';
import '../AniyomiDesktop/DesktopAniyomiSourceMethods.dart';
import '../Mangayomi/http/m_client.dart';
import 'Models/Source.dart';

class DesktopTsundokuSourceMethods extends DesktopAniyomiSourceMethods {
  DesktopTsundokuSourceMethods(super.source);

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    final episode =
        XEpisode(name: chapterTitle, url: chapterId, episodeNumber: '0');
    final pages = await getPageList(episode, parameters: parameters);
    if (pages.isEmpty) {
      final res = await BridgeDispatcher().invokeMethod('getNovelPageText', {
        'sourceId': source.id,
        'page': {
          'index': 0,
          'url': chapterId,
        },
        if (parameters != null) 'parameters': parameters.toJson(),
      });
      return res?.toString();
    }

    final parts = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final res = await BridgeDispatcher().invokeMethod('getNovelPageText', {
        'sourceId': source.id,
        'page': {
          'index': i,
          'url': page.url,
          'imageUrl': page.url,
        },
        if (parameters != null) 'parameters': parameters.toJson(),
      });
      if (res is String && res.isNotEmpty) {
        parts.add(res);
      }
    }
    return parts.join('\n');
  }
}

class DesktopTsundokuExtensions extends DesktopExtensionBase {
  final _client = MClient.init();

  @override
  String get id => 'tsundoku-desktop';

  @override
  String get name => 'Tsundoku';

  @override
  String get icon =>
      'https://raw.githubusercontent.com/tsundoku-otaku/tsundoku/main/app/src/main/ic_launcher-playstore.png';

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
      DesktopTsundokuSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      TsundokuSource.fromJson(json);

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
  Future<void> fetchNovelExtensions() async {
    final targetRepos = getReposRx(ItemType.novel).value;
    final List<Source> allSources = [];

    for (final repo in targetRepos) {
      try {
        final rawUrl = repo.url.trim();
        final indexUrl = rawUrl.endsWith('.json')
            ? rawUrl
            : '${rawUrl.replaceAll(RegExp(r'/+$'), '')}/index.min.json';
        final response = await _client.get(Uri.parse(indexUrl));
        if (response.statusCode != 200) continue;

        final decoded = jsonDecode(response.body);
        if (decoded is! List) continue;

        final baseUrl = rawUrl.endsWith('.json')
            ? rawUrl.substring(0, rawUrl.lastIndexOf('/'))
            : rawUrl.replaceAll(RegExp(r'/+$'), '');

        for (final entry in decoded) {
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);
          final pkg = map['pkg']?.toString() ?? '';
          final apk = map['apk']?.toString() ?? '';
          final version = map['version']?.toString() ?? '';
          final lang = map['lang']?.toString() ?? 'all';
          final nsfw = map['nsfw'] == 1 || map['nsfw'] == true;
          final iconUrl = pkg.isNotEmpty ? '$baseUrl/icon/$pkg.png' : '';
          final apkUrl = apk.isNotEmpty ? '$baseUrl/apk/$apk' : '';

          allSources.add(
            TsundokuSource(
              id: pkg,
              name: map['name']?.toString() ?? pkg,
              lang: lang,
              isNsfw: nsfw,
              iconUrl: iconUrl,
              version: version,
              apkUrl: apkUrl,
              apkName: apk,
              pkgName: pkg,
              repo: repo.url,
              itemType: ItemType.novel,
            ),
          );
        }
      } catch (e) {
        Logger.log('DesktopTsundoku fetchNovelExtensions error: $e');
      }
    }

    getAvailableRx(ItemType.novel).value = allSources;
    saveCachedSources(ItemType.novel, allSources);
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {}

  @override
  Future<void> fetchInstalledMangaExtensions() async {}

  @override
  Future<void> fetchInstalledNovelExtensions() async {
    try {
      final extPath = await getExtensionsPath('Tsundoku');
      final dir = Directory(extPath);
      if (!await dir.exists()) {
        getInstalledRx(ItemType.novel).value = [];
        return;
      }

      final result = await BridgeDispatcher().invokeMethod('loadExtensions', {
        'path': extPath,
      });

      final List<dynamic> list = result is String
          ? (jsonDecode(result) as List? ?? [])
          : (result as List? ?? []);

      final sources = list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((m) => m['itemType'] == 2 || m['type'] == 'novel')
          .map((m) => TsundokuSource.fromJson(m))
          .toList();

      getInstalledRx(ItemType.novel).value = sources;
    } catch (e) {
      Logger.log('DesktopTsundoku fetchInstalledNovelExtensions error: $e');
    }
  }

  @override
  Future<void> installSource(Source source) async {
    final aSource = source is TsundokuSource
        ? source
        : TsundokuSource.fromJson(source.toJson());
    final apkUrl = aSource.apkUrl;
    if (apkUrl == null || apkUrl.isEmpty) {
      throw Exception('APK URL is missing for ${source.name}');
    }

    final extPath = await getExtensionsPath('Tsundoku');
    await Directory(extPath).create(recursive: true);

    final baseName = aSource.pkgName ?? aSource.id ?? 'novel';
    final tempApk = p.join(extPath, '$baseName.apk');
    final outJar = p.join(extPath, '$baseName.jar');

    final response = await _client.get(Uri.parse(apkUrl));
    if (response.statusCode != 200) {
      throw Exception('Failed to download APK: HTTP ${response.statusCode}');
    }
    await File(tempApk).writeAsBytes(response.bodyBytes);

    await BridgeDispatcher().invokeMethod('convertApk', {
      'apkPath': tempApk,
      'outJarPath': outJar,
    });

    if (await File(tempApk).exists()) {
      await File(tempApk).delete();
    }

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final aSource = source is ASource ? source : ASource.fromJson(source.toJson());
    final extPath = await getExtensionsPath('Tsundoku');
    final baseName = aSource.pkgName ?? aSource.id ?? '';
    if (baseName.isNotEmpty) {
      final jarFile = File(p.join(extPath, '$baseName.jar'));
      if (await jarFile.exists()) {
        await jarFile.delete();
      }
    }
    if (source.id != null) {
      await BridgeDispatcher()
          .invokeMethod('unloadExtension', {'sourceId': source.id});
    }
    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }
}
