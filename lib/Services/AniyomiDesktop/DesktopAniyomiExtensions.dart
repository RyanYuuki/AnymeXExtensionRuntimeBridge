import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import '../Aniyomi/PbDecoder.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../Models/Source.dart';
import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Runtime/Bridge/BridgeDispatcher.dart';
import '../../Runtime/DesktopExtensionBase.dart';
import 'package:get/get.dart';
import '../Aniyomi/Models/Source.dart';
import '../Mangayomi/http/m_client.dart';
import 'DesktopAniyomiSourceMethods.dart';

class DesktopAniyomiExtensions extends DesktopExtensionBase {
  final _client = MClient.init();

  @override
  String get id => 'aniyomi-desktop';

  @override
  String get name => 'Aniyomi';

  @override
  String get icon => 'https://aniyomi.org/img/logo-128px.png';

  @override
  bool get supportsNovel => false;

  @override
  bool get requiresPlugin => true;

  @override
  SourceMethods createSourceMethods(Source source) =>
      DesktopAniyomiSourceMethods(source);

  Future<String> _getExtensionsPath() async {
    return getExtensionsPath('Aniyomi');
  }

  Future<String> _getToolsPath() async {
    return getToolsPath();
  }

  @override
  Source parseSourceJson(Map<String, dynamic> json) => ASource.fromJson(json);

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    final list = await _loadInstalled(ItemType.anime);
    getInstalledRx(ItemType.anime).value = list;
    _filterCachedAvailable(ItemType.anime);
    final available = getRawAvailableRx(ItemType.anime).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.anime);
    }
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    final list = await _loadInstalled(ItemType.manga);
    getInstalledRx(ItemType.manga).value = list;
    _filterCachedAvailable(ItemType.manga);
    final available = getRawAvailableRx(ItemType.manga).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.manga);
    }
  }

  void _filterCachedAvailable(ItemType type) {
    final raw = getRawAvailableRx(type).value;
    if (raw.isNotEmpty) {
      final installedIds = getInstalledRx(type).value.map((e) => e.id).toSet();
      getAvailableRx(type).value = List.unmodifiable(
        raw.where((s) => !installedIds.contains(s.id)),
      );
    }
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  Future<List<Source>> _loadInstalled(ItemType type) async {
    try {
      final extPath = await _getExtensionsPath();
      final result = await BridgeDispatcher().invokeMethod('loadExtensions', {
        'folderPath': extPath,
      });

      final parsed = <ASource>[];

      List<dynamic> list = [];
      if (result is List) {
        list = result;
      } else if (result is String) {
        try {
          final decoded = jsonDecode(result);
          if (decoded is List) {
            list = decoded;
          } else if (decoded is Map && decoded['data'] is List) {
            list = decoded['data'] as List;
          }
        } catch (_) {}
      } else if (result is Map && result['data'] is List) {
        list = result['data'] as List;
      }

      for (final e in list) {
        final map = e as Map<String, dynamic>;
        final detectedType =
            map['type'] == 'anime' ? ItemType.anime : ItemType.manga;
        if (detectedType != type) continue;

        final className = map['className'] as String;
        final pkgName = (map['pkgName'] as String?)?.isNotEmpty == true
            ? map['pkgName'] as String
            : (className.contains('.')
                ? className.substring(0, className.lastIndexOf('.'))
                : className);
        final iconUrl = getVal<String>('desktop_ext_icon_$pkgName') ??
            'https://aniyomi.org/img/logo-128px.png';
        final savedVersion = getVal<String>('desktop_ext_version_$pkgName');
        final version = savedVersion ?? map['version'] as String? ?? '1.0.0';

        final aSource = ASource(
          id: map['id']?.toString() ?? className,
          name: map['name'] as String?,
          lang: map['lang'] as String?,
          pkgName: pkgName,
          version: version,
          isNsfw: map['isNsfw'] as bool? ?? false,
          baseUrl: map['baseUrl'] as String?,
          itemType: detectedType,
          iconUrl: iconUrl,
        );
        aSource.managerId = id;

        parsed.add(aSource);
      }

      return parsed;
    } catch (e) {
      Logger.log('Failed to load desktop extensions: $e');
      return [];
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    final res = await _fetchExtensions(ItemType.anime);
    getAvailableRx(ItemType.anime).value = res;
  }

  @override
  Future<void> fetchMangaExtensions() async {
    final res = await _fetchExtensions(ItemType.manga);
    getAvailableRx(ItemType.manga).value = res;
  }

  @override
  Future<void> fetchNovelExtensions() async {}

  Future<List<Source>> _fetchExtensions(ItemType type) async {
    final repos = _loadRepos(type);
    if (repos.isEmpty) {
      saveCachedSources(type, const [], raw: true);
      saveCachedSources(type, const []);
      getAvailableRx(type).value = const [];
      getRawAvailableRx(type).value = const [];
      return const [];
    }

    getReposRx(type).value = repos;

    final results = await Future.wait(repos.map((r) => _fetchRepo(r, type)));
    final all = results.expand((e) => e).toList(growable: false);

    if (repos.isNotEmpty && all.isEmpty) {
      Logger.log("No sources fetched for $id ($type). Keeping cached sources.");
      return getAvailableRx(type).value;
    }

    final installed = getInstalledRx(type).value;
    final installedIds = installed.map((e) => e.id).toSet();

    _detectUpdates(all.whereType<ASource>().toList(), type);

    getRawAvailableRx(type).value = List.unmodifiable(all);

    final available = List<Source>.unmodifiable(
      all.where((s) => !installedIds.contains(s.id)),
    );

    saveCachedSources(type, all, raw: true);
    saveCachedSources(type, available);

    return available;
  }

  Future<List<Source>> _fetchRepo(Repo repo, ItemType type) async {
    try {
      final res = await _client.get(Uri.parse(repo.url));
      if (res.statusCode != 200) return const [];
      return await compute(_parseExtensions, (res.bodyBytes, repo.url, type));
    } catch (e) {
      Logger.log("Repo failed ${repo.url}: $e");
      return const [];
    }
  }

  static List<Source> _parseExtensions(
    (Uint8List bodyBytes, String repoUrl, ItemType itemType) args,
  ) {
    final (bodyBytes, repoUrl, targetType) = args;

    try {
      var bytes = bodyBytes as List<int>;
      if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
        try {
          bytes = gzip.decode(bytes);
        } catch (e) {
          Logger.log("Failed to decompress gzip repo index: $e");
        }
      }

      final isJson = bytes.isNotEmpty && (bytes[0] == 0x7B || bytes[0] == 0x5B);
      final List<dynamic> decoded;
      if (isJson) {
        final body = utf8.decode(bytes);
        final parsed = jsonDecode(body);
        if (parsed is List) {
          decoded = parsed;
        } else if (parsed is Map && parsed['extensionList'] != null) {
          final extList = parsed['extensionList'];
          if (extList is Map && extList['extensions'] is List) {
            decoded = (extList['extensions'] as List).map((ext) {
              final extMap = ext as Map<String, dynamic>;
              final res = extMap['resources'] as Map<String, dynamic>?;
              final sources = extMap['sources'] as List<dynamic>?;
              final warning = extMap['contentWarning'];
              final isNsfw = warning == 'CONTENT_WARNING_NSFW' ||
                  warning == 'CONTENT_WARNING_MIXED' ||
                  warning == 2 ||
                  warning == 3;
              return {
                'name': extMap['name'],
                'pkg': extMap['packageName'] ?? extMap['pkg'],
                'apk': res?['apkUrl']?.toString().split('/').last ??
                    extMap['apk'],
                'apkUrl': res?['apkUrl'],
                'iconUrl': res?['iconUrl'],
                'lang': (sources != null && sources.isNotEmpty)
                    ? (sources.first as Map<String, dynamic>)['language'] ??
                        'all'
                    : 'all',
                'code': extMap['versionCode'] ?? extMap['code'],
                'version': extMap['versionName'] ?? extMap['version'],
                'isNsfw': isNsfw,
                'sources': sources?.map((s) {
                  final sm = s as Map<String, dynamic>;
                  return {
                    'id': sm['id'],
                    'name': sm['name'],
                    'lang': sm['language'] ?? sm['lang'],
                    'baseUrl': sm['homeUrl'] ?? sm['baseUrl'],
                  };
                }).toList(),
              };
            }).toList();
          } else {
            return const [];
          }
        } else {
          return const [];
        }
      } else {
        decoded = PbDecoder.decodeIndex(bytes);
      }

      var baseIconUrl = repoUrl
          .replaceAll('/index.min.json', '')
          .replaceAll('/index.json', '')
          .replaceAll('/index.pb.gz', '')
          .replaceAll('/index.pb', '');
      if (baseIconUrl.endsWith('/')) {
        baseIconUrl = baseIconUrl.substring(0, baseIconUrl.length - 1);
      }
      final sources = <Source>[];

      for (final item in decoded) {
        final map = item as Map<String, dynamic>;
        final name = map['name'] as String? ?? '';
        final pkg = map['pkg'] as String? ?? '';

        var detectedType = (name.startsWith('AniZen: ') ||
                name.startsWith('Aniyomi: '))
            ? ItemType.anime
            : name.startsWith('Tachiyomi: ')
                ? ItemType.manga
                : null;

        if (detectedType == null) {
          if (pkg.contains('.anime.')) {
            detectedType = ItemType.anime;
          } else if (pkg.contains('.manga.')) {
            detectedType = ItemType.manga;
          } else {
            detectedType = targetType;
          }
        }

        if (detectedType != targetType) continue;

        final rawIconUrl = map['iconUrl'] as String? ?? '';
        final rawApkUrl = map['apkUrl'] as String? ?? '';

        var cleanName = name;
        if (cleanName.startsWith('AniZen: ')) {
          cleanName = cleanName.substring(8);
        } else if (cleanName.startsWith('Aniyomi: ')) {
          cleanName = cleanName.substring(9);
        } else if (cleanName.startsWith('Tachiyomi: ')) {
          cleanName = cleanName.substring(10);
        }

        sources.add(
          ASource(
            id: map["sources"] != null &&
                    map["sources"] is List &&
                    (map["sources"] as List).isNotEmpty
                ? (map["sources"] as List).first['id']?.toString() ?? ''
                : '',
            name: cleanName,
            pkgName: map['pkg']?.toString(),
            apkName: (rawApkUrl.startsWith('http') ? rawApkUrl : map['apk'])?.toString(),
            lang: map['lang'] is List
                ? (map['lang'] as List).map((e) => e.toString()).join(',')
                : map['lang']?.toString(),
            version: map['version']?.toString(),
            isNsfw: map['isNsfw'] ?? false,
            itemType: detectedType,
            repo: repoUrl,
            iconUrl: rawIconUrl.startsWith('http')
                ? rawIconUrl
                : "$baseIconUrl/icon/${map['pkg']}.png",
          ),
        );
      }

      final Map<String, List<ASource>> grouped = {};
      for (final s in sources) {
        final key = (s as ASource).pkgName ?? s.name ?? "unknown";
        grouped.putIfAbsent(key, () => []).add(s);
      }

      final filtered = <ASource>[];
      for (final group in grouped.values) {
        if (group.length > 1) {
          final allSource = group.firstWhere((s) => s.lang == 'all',
              orElse: () => group.firstWhere((s) => s.lang == 'en',
                  orElse: () => group.first));
          for (final s in group) {
            s.langs = group;
          }
          filtered.add(allSource);
        } else {
          filtered.add(group.first);
        }
      }

      return List.unmodifiable(filtered);
    } catch (e) {
      debugPrint(
          "AnymeXExtensionBridge: [Desktop Source] Failed to parse extensions from $repoUrl: $e");
      return const [];
    }
  }

  void _detectUpdates(List<ASource> available, ItemType type) {
    final installed = getInstalledRx(type).value.whereType<ASource>().toList();

    bool changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      final repo = available.firstWhereOrNull((s) {
        if (inst.pkgName != null && inst.pkgName!.isNotEmpty) {
          return s.pkgName == inst.pkgName;
        }
        return s.id == inst.id || s.name == inst.name;
      });

      if (repo == null) continue;

      if (compareVersions(repo.version ?? "0", inst.version ?? "0") > 0) {
        installed[i] = inst
          ..hasUpdate = true
          ..apkName = repo.apkName
          ..iconUrl = repo.iconUrl
          ..versionLast = repo.version;

        changed = true;
      }
    }

    if (changed) {
      getInstalledRx(type).value = List.unmodifiable(installed);
    }
  }

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    try {
      final uri = Uri.tryParse(repoUrl);
      if (uri == null || !uri.hasScheme) {
        throw Exception("Invalid repo URL");
      }

      final repos = _loadRepos(type);
      if (repos.any((r) => r.url == repoUrl)) return;

      final res = await _client.get(uri);
      if (res.statusCode != 200) {
        throw Exception("Failed to fetch repo");
      }

      final repo = Repo(
        url: repoUrl,
        iconUrl: Extension.resolveRepoIconUrl(repoUrl),
        managerId: id,
      );
      final updatedRepos = List<Repo>.from(repos)..add(repo);
      _saveRepos(updatedRepos, type);

      final parsed = await compute(
        _parseExtensions,
        (res.bodyBytes, repoUrl, type),
      );

      final rx = getAvailableRx(type);
      final existing = rx.value;
      final merged = {
        for (final s in existing) s.id: s,
        for (final s in parsed) s.id: s,
      }.values.toList(growable: false);

      rx.value = List.unmodifiable(merged);
      getReposRx(type).value = updatedRepos;
    } catch (e) {
      Logger.log("Failed to add repo $repoUrl: $e");
      rethrow;
    }
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    try {
      final repos = _loadRepos(type)
          .where((r) => !Extension.isMatchingRepoUrl(r.url, repoUrl))
          .toList(growable: false);
      _saveRepos(repos, type);
      getReposRx(type).value = repos;

      purgeRepoFromAvailable(repoUrl, type);
    } catch (e) {
      Logger.log("Failed to remove repo $repoUrl: $e");
    }
  }

  List<Repo> _loadRepos(ItemType type) {
    try {
      final newKey = 'aniyomi${type.name}Repos';
      final oldKey = 'aniyomi${type.name}ReposV2';

      final raw = getVal(newKey) ?? getVal(oldKey);
      if (raw == null) return const [];

      final repos = <Repo>[];
      if (raw is List) {
        for (final item in raw) {
          try {
            if (item is String) {
              final trimmed = item.trim();
              if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
                final decoded = jsonDecode(trimmed);
                if (decoded is Map<String, dynamic>) {
                  repos.add(Repo.fromJson(decoded));
                } else if (decoded is Map) {
                  repos.add(Repo.fromJson(Map<String, dynamic>.from(decoded)));
                }
              } else if (trimmed.isNotEmpty) {
                repos.add(Repo(
                  url: trimmed,
                  iconUrl: Extension.resolveRepoIconUrl(trimmed),
                  managerId: id,
                ));
              }
            } else if (item is Map<String, dynamic>) {
              repos.add(Repo.fromJson(item));
            } else if (item is Map) {
              repos.add(Repo.fromJson(Map<String, dynamic>.from(item)));
            }
          } catch (_) {}
        }
      }
      return repos.toSet().toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  void _saveRepos(List<Repo> repos, ItemType type) {
    final key = 'aniyomi${type.name}Repos';
    setVal(
      key,
      repos.toSet().map((e) => jsonEncode(e.toJson())).toList(growable: false),
    );
  }

  @override
  Future<void> installSource(Source source, {String? customPath}) async {
    var aSource = source as ASource;
    if (aSource.apkUrl == null || aSource.apkUrl!.isEmpty) {
      final type = aSource.itemType ?? ItemType.anime;
      final available = getAvailableRx(type).value.whereType<ASource>();
      final repoMatch = available.firstWhereOrNull((s) =>
          (s.pkgName != null && s.pkgName == aSource.pkgName) ||
          s.id == aSource.id ||
          s.name == aSource.name);
      if (repoMatch != null) {
        aSource.apkName = repoMatch.apkName;
        aSource.iconUrl = repoMatch.iconUrl;
        aSource.repo = repoMatch.repo;
      }
    }

    if (aSource.apkUrl == null || aSource.apkUrl!.isEmpty) {
      return Future.error('Source APK URL is required for installation.');
    }

    try {
      final pkgName = aSource.pkgName ??
          aSource.apkName?.replaceAll('.apk', '') ??
          'unknown_ext';

      final extDir = await _getExtensionsPath();
      final tempZipFile = File(p.join(
          Directory.systemTemp.path,
          '${pkgName}_${DateTime.now().millisecondsSinceEpoch}.apk'));

      final apkRes = await _client.get(Uri.parse(aSource.apkUrl!));
      if (apkRes.statusCode != 200) {
        throw Exception(
            'Failed to download extension APK: HTTP ${apkRes.statusCode}');
      }
      await tempZipFile.writeAsBytes(apkRes.bodyBytes);

      final outJarPath = p.join(extDir, '$pkgName.jar');
      Logger.log("Converting Aniyomi APK to JAR via sidecar (embedded dex2jar)...");

      try {
        await BridgeDispatcher().invokeMethod('convertApk', {
          'apkPath': tempZipFile.path,
          'outJarPath': outJarPath,
        });
      } finally {
        try {
          if (await tempZipFile.exists()) await tempZipFile.delete();
        } catch (_) {}
      }

      if (!File(outJarPath).existsSync()) {
        throw Exception("Conversion finished but output JAR was not created at $outJarPath");
      }

      if (aSource.iconUrl != null) {
        setVal('desktop_ext_icon_$pkgName', aSource.iconUrl);
      }
      final versionToSave = aSource.hasUpdate == true ? aSource.versionLast : aSource.version;
      if (versionToSave != null) {
        setVal('desktop_ext_version_$pkgName', versionToSave);
      }

      final avail = getAvailableRx(aSource.itemType!);
      avail.value = avail.value.where((e) => e.id != aSource.id).toList();
      saveCachedSources(aSource.itemType!, avail.value);

      if (aSource.itemType == ItemType.anime) {
        await fetchInstalledAnimeExtensions();
      } else {
        await fetchInstalledMangaExtensions();
      }
    } catch (e) {
      Logger.log('Error installing desktop source: $e');
      rethrow;
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as ASource;
    final pkgName = s.pkgName;
    if (pkgName == null || pkgName.isEmpty) {
      throw Exception('Source ID required');
    }

    try {
      try {
        await BridgeDispatcher()
            .invokeMethod('unloadExtension', {'sourceId': s.id});
      } catch (e) {
        Logger.log('Warning: Could not natively unload extension from JVM: $e');
      }

      final extPath = await _getExtensionsPath();
      final jarPath = p.join(extPath, '$pkgName.jar');

      if (File(jarPath).existsSync()) File(jarPath).deleteSync();
      KvStore.remove('desktop_ext_icon_$pkgName');
      KvStore.remove('desktop_ext_version_$pkgName');

      final raw = getRawAvailableRx(s.itemType!).value;
      final installed =
          getInstalledRx(s.itemType!).value.where((e) => e.id != s.id).toList();
      getInstalledRx(s.itemType!).value = installed;

      final installedIds = installed.map((e) => e.id).toSet();
      getAvailableRx(s.itemType!).value = List.unmodifiable(
        raw.where((e) => !installedIds.contains(e.id)),
      );

      Logger.log('Successfully uninstalled desktop package: $pkgName');
    } catch (e) {
      Logger.log('Error uninstalling $pkgName: $e');
      rethrow;
    }
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Set<String> get schemes => {"aniyomi", "tachiyomi", "anizen", "mihon"};

  @override
  void handleSchemes(Uri uri) {
    final url = uri.queryParameters["url"];
    if (url != null && url.isNotEmpty) {
      final scheme = uri.scheme.toLowerCase();
      addRepo(
        url,
        (scheme == "aniyomi" || scheme == "anizen")
            ? ItemType.anime
            : ItemType.manga,
      );
    }
  }
}
