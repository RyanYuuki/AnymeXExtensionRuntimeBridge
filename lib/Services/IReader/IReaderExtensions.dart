import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/Source.dart';
import '../../Network/SharedHttpClient.dart';
import '../../Runtime/Bridge/BridgeDispatcher.dart';
import '../../Settings/KvStore.dart';
import 'IReaderSourceMethods.dart';
import 'Models/IReaderSource.dart';

class IReaderExtensions extends Extension {
  static const String _installedIdsKey = 'ireader_installed_ids';
  static const Map<String, String> _langMap = {
    'tu': 'tr',
    'in': 'id',
    'jp': 'ja',
    'cn': 'zh',
    'kr': 'ko',
    'vn': 'vi',
    'br': 'pt-BR',
  };

  @override
  String get id => 'ireader';

  @override
  String get name => 'IReader';

  @override
  String get icon => 'https://raw.githubusercontent.com/IReaderorg/IReader/main/android/src/main/res/mipmap-xxxhdpi/ic_launcher.png';

  @override
  bool get supportsAnime => false;

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => true;

  @override
  bool get requiresPlugin => true;

  @override
  SourceMethods createSourceMethods(Source source) => IReaderSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) => IReaderSource.fromJson(json);

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.novel) return;
    await saveRepo(Repo(url: repoUrl, managerId: canonicalId), type);
    await fetchNovelExtensions();
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    if (type != ItemType.novel) return;
    await deletePersistedRepo(repoUrl, type);
    purgeRepoFromAvailable(repoUrl, type);
  }

  Future<String> _getBaseDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docDir.path, 'ireader_extensions'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }

  Future<dynamic> _invokeLoad(String extId, String path, String className) {
    final args = {
      'id': extId,
      'path': path,
      'className': className,
    };
    if (Platform.isAndroid) {
      return const MethodChannel('ireaderExtensionBridge')
          .invokeMethod('loadExtension', args);
    }
    return BridgeDispatcher().invokeMethod('ireaderLoadExtension', args);
  }

  Future<void> _invokeUnload(String extId) async {
    try {
      if (Platform.isAndroid) {
        await const MethodChannel('ireaderExtensionBridge')
            .invokeMethod('unloadExtension', {'id': extId});
      } else {
        await BridgeDispatcher().invokeMethod('ireaderUnloadExtension', {'id': extId});
      }
    } catch (_) {}
  }

  @override
  Future<void> fetchAnimeExtensions() async {}

  @override
  Future<void> fetchMangaExtensions() async {}

  @override
  Future<void> fetchNovelExtensions() async {
    final targetRepos = getReposRx(ItemType.novel).value;
    final out = <Source>[];

    for (final repo in targetRepos) {
      try {
        final rawUrl = repo.url.trim();
        final resp = await SharedHttpClient.client.get(Uri.parse(rawUrl));
        if (resp.statusCode != 200) continue;
        final decoded = jsonDecode(resp.body);
        if (decoded is! List) continue;

        final baseNoQuery = rawUrl.split('?').first;
        final slash = baseNoQuery.lastIndexOf('/');
        final base = slash >= 0 ? baseNoQuery.substring(0, slash) : baseNoQuery;

        for (final entry in decoded.whereType<Map>()) {
          final m = Map<String, dynamic>.from(entry);
          final pkg = m['pkg']?.toString().trim() ?? '';
          final apk = m['apk']?.toString().trim() ?? '';
          if (pkg.isEmpty || apk.isEmpty) continue;
          final stem = apk
              .replaceFirst(RegExp(r'\.apk$', caseSensitive: false), '')
              .replaceAll(' ', '%20');
          final rawLang = (m['lang']?.toString() ?? 'en').toLowerCase();
          final lang = _langMap[rawLang] ?? rawLang;
          final nsfwRaw = m['nsfw'];
          final isNsfw = nsfwRaw == true || (nsfwRaw is num && nsfwRaw.toInt() == 1);

          out.add(IReaderSource(
            id: pkg,
            name: m['name']?.toString() ?? pkg,
            lang: lang,
            isNsfw: isNsfw,
            iconUrl: '$base/icon/$stem.png',
            version: m['version']?.toString() ?? '1.0',
            repo: rawUrl,
            pkg: pkg,
            apkUrl: '$base/apk/$stem.apk',
            jarUrl: '$base/jar/$stem.jar',
            className: 'tachiyomix.extension.Extension',
          ));
        }
      } catch (e) {
        Logger.log('IReader fetch error (${repo.url}): $e');
      }
    }

    getAvailableRx(ItemType.novel).value = out;
    saveCachedSources(ItemType.novel, out);
  }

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
    final list = <Source>[];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      for (final extId in ids) {
        final raw = getVal<String>('ireader_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        final src = IReaderSource.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
        if (src.localPath != null && await File(src.localPath!).exists()) {
          try {
            final info = await _invokeLoad(
              extId,
              src.localPath!,
              src.className ?? 'tachiyomix.extension.Extension',
            );
            if (info is Map) {
              src.baseUrl = info['baseUrl']?.toString() ?? src.baseUrl;
              src.supportsLatest = info['supportsLatest'] == true;
            }
          } catch (e) {
            Logger.log('IReader load failed for $extId: $e');
          }
          list.add(src);
        }
      }
    } catch (e) {
      Logger.log('IReader fetchInstalled error: $e');
    }
    getInstalledRx(ItemType.novel).value = list;
  }

  @override
  Future<void> installSource(Source source) async {
    final s = source is IReaderSource ? source : IReaderSource.fromJson(source.toJson());
    final extId = s.id ?? s.pkg ?? '';
    final url = Platform.isAndroid ? s.apkUrl : s.jarUrl;
    if (extId.isEmpty || url == null || url.isEmpty) {
      throw Exception('IReader download URL missing for ${s.name}');
    }
    final resp = await SharedHttpClient.client.get(Uri.parse(url));
    if (resp.statusCode != 200) {
      throw Exception('Failed to download IReader extension: HTTP ${resp.statusCode}');
    }

    final ext = Platform.isAndroid ? 'apk' : 'jar';
    final baseDir = await _getBaseDir();
    final localFile = File(p.join(baseDir, '$extId.$ext'));
    await localFile.writeAsBytes(resp.bodyBytes);

    final cls = s.className ?? 'tachiyomix.extension.Extension';
    final info = await _invokeLoad(extId, localFile.path, cls);
    final installed = IReaderSource.fromJson(s.toJson())
      ..localPath = localFile.path
      ..className = cls
      ..baseUrl = (info is Map ? info['baseUrl']?.toString() : null) ?? s.baseUrl
      ..supportsLatest = (info is Map ? info['supportsLatest'] == true : false);

    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }
    if (!ids.contains(extId)) ids.add(extId);
    await KvStore.set(_installedIdsKey, jsonEncode(ids));
    await KvStore.set('ireader_ext_$extId', jsonEncode(installed.toJson()));

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id ?? '';
    if (extId.isEmpty) return;

    await _invokeUnload(extId);
    final raw = getVal<String>('ireader_ext_$extId');
    if (raw != null && raw.isNotEmpty) {
      try {
        final src = IReaderSource.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
        if (src.localPath != null && src.localPath!.isNotEmpty) {
          final f = File(src.localPath!);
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
    await KvStore.remove('ireader_ext_$extId');

    await fetchInstalledNovelExtensions();
  }

  @override
  Future<void> updateSource(Source source) => installSource(source);
}
