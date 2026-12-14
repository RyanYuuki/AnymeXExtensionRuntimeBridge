import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_apps/device_apps.dart';
import 'package:flutter/services.dart';
import 'package:install_plugin/install_plugin.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Aniyomi/Models/Source.dart';
import '../Mangayomi/http/m_client.dart';

class TsundokuExtensions extends Extension {
  final _client = MClient.init();

  @override
  String get id => 'tsundoku';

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
      TsundokuSourceMethods(source);

  static const platform = MethodChannel('tsundokuExtensionBridge');

  @override
  Map<String, ExtensionSetting>? get settings => {
        'use_internal_novel_extension_loading': ExtensionSetting(
          label: 'Tsundoku Internal Novel Extensions',
          description:
              'Install novel extensions only to AnymeX (No Package Manager)',
          value: getVal<bool>('use_internal_novel_extension_loading',
                  defaultValue: false) ??
              false,
          type: 'bool',
          onChanged: (val) {
            setVal('use_internal_novel_extension_loading', val as bool);
          },
        ),
        'custom_novel_apk_path': ExtensionSetting(
          label: 'Custom Novel APK Path',
          description: 'Custom path to load novel extension APKs from',
          value:
              getVal<String>('custom_novel_apk_path', defaultValue: '') ?? '',
          type: 'string',
          onChanged: (val) {
            setVal('custom_novel_apk_path', val as String);
          },
        ),
      };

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

          final sourcesList = map['sources'];
          if (sourcesList is List && sourcesList.isNotEmpty) {
            for (final s in sourcesList) {
              if (s is! Map) continue;
              final sm = Map<String, dynamic>.from(s);
              allSources.add(
                TsundokuSource(
                  id: sm['id']?.toString() ?? pkg,
                  name: sm['name']?.toString() ?? map['name']?.toString() ?? pkg,
                  baseUrl: sm['baseUrl']?.toString() ?? '',
                  lang: sm['lang']?.toString() ?? lang,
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
          } else {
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
        }
      } catch (e) {
        Logger.log('Tsundoku fetchNovelExtensions error: $e');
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
      final customPath =
          getVal<String>('custom_novel_apk_path', defaultValue: '');
      final result = await platform.invokeMethod(
        'getInstalledNovelExtensions',
        customPath != null && customPath.isNotEmpty ? customPath : null,
      );

      final list = (result as List?) ?? [];
      final sources = list
          .whereType<Map>()
          .map((e) => TsundokuSource.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      getInstalledRx(ItemType.novel).value = sources;
    } catch (e) {
      Logger.log('Tsundoku fetchInstalledNovelExtensions error: $e');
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

    final tempDir = await getTemporaryDirectory();
    final fileName =
        aSource.apkName ?? '${aSource.pkgName ?? aSource.id ?? 'novel'}.apk';
    final filePath = path.join(tempDir.path, fileName);

    final response = await _client.get(Uri.parse(apkUrl));
    if (response.statusCode != 200) {
      throw Exception('Failed to download APK: HTTP ${response.statusCode}');
    }
    await File(filePath).writeAsBytes(response.bodyBytes);

    final useInternal = getVal<bool>('use_internal_novel_extension_loading',
            defaultValue: false) ??
        false;
    if (useInternal) {
      await platform.invokeMethod('installSourceInternal', {'apkPath': filePath});
    } else {
      await InstallPlugin.installApk(filePath);
    }

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final aSource = source is ASource ? source : ASource.fromJson(source.toJson());
    final pkgName = aSource.pkgName;
    if (pkgName == null || pkgName.isEmpty) return;

    final useInternal = getVal<bool>('use_internal_novel_extension_loading',
            defaultValue: false) ??
        false;
    if (useInternal || source.isPrivate == true) {
      await platform
          .invokeMethod('uninstallSourceInternal', {'packageName': pkgName});
    } else {
      await DeviceApps.uninstallApp(pkgName);
    }

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      TsundokuSource.fromJson(json);
}
