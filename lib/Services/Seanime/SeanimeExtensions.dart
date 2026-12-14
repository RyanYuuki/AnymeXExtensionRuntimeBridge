import 'dart:async';
import 'dart:convert';

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Mangayomi/http/m_client.dart';

class SeanimeExtensions extends Extension {
  final _client = MClient.init();

  static const String _installedIdsKey = 'seanime_installed_ids';

  @override
  String get id => 'seanime';

  @override
  String get name => 'Seanime';

  @override
  String get icon =>
      'https://raw.githubusercontent.com/5rahim/seanime/main/seanime-web/public/logo_2.png';

  @override
  bool get supportsAnime => true;

  @override
  bool get supportsManga => true;

  @override
  bool get supportsNovel => false;

  @override
  SourceMethods createSourceMethods(Source source) =>
      SeanimeSourceMethods(source);

  @override
  Source parseSourceJson(Map<String, dynamic> json) =>
      SeanimeSource.fromJson(json);

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    if (type == ItemType.novel) return;
    final rx = getReposRx(type);
    if (!rx.value.any((r) => r.url == repoUrl)) {
      rx.value = [...rx.value, Repo(url: repoUrl, managerId: id)];
    }
    if (type == ItemType.anime) {
      await fetchAnimeExtensions();
    } else {
      await fetchMangaExtensions();
    }
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    if (type == ItemType.novel) return;
    final rx = getReposRx(type);
    rx.value = rx.value.where((r) => r.url != repoUrl).toList();
    purgeRepoFromAvailable(repoUrl, type);
  }

  List<SeanimeSource> _loadAllInstalled() {
    final rawIds = getVal<String>(_installedIdsKey);
    if (rawIds == null || rawIds.isEmpty) return [];
    try {
      final ids = (jsonDecode(rawIds) as List).map((e) => e.toString()).toList();
      final list = <SeanimeSource>[];
      for (final extId in ids) {
        final raw = getVal<String>('seanime_ext_$extId');
        if (raw == null || raw.isEmpty) continue;
        final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        list.add(SeanimeSource.fromJson(map));
      }
      return list;
    } catch (e) {
      Logger.log('Seanime _loadAllInstalled error: $e');
      return [];
    }
  }

  void _saveInstalled(SeanimeSource src) {
    final rawIds = getVal<String>(_installedIdsKey);
    final ids = <String>[];
    if (rawIds != null && rawIds.isNotEmpty) {
      try {
        ids.addAll((jsonDecode(rawIds) as List).map((e) => e.toString()));
      } catch (_) {}
    }
    final extId = src.id ?? '';
    if (extId.isEmpty) return;
    if (!ids.contains(extId)) {
      ids.add(extId);
      setVal(_installedIdsKey, jsonEncode(ids));
    }
    setVal('seanime_ext_$extId', jsonEncode(src.toJson()));
    if (src.payload != null && src.payload!.isNotEmpty) {
      setVal('seanime_payload_$extId', src.payload!);
    }
  }

  void _removeInstalled(String extId) {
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
    setVal('seanime_ext_$extId', '');
    setVal('seanime_payload_$extId', '');
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    final list = _loadAllInstalled()
        .where((s) => s.extensionType == 'onlinestream-provider')
        .toList();
    getInstalledRx(ItemType.anime).value = list;
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    final list = _loadAllInstalled()
        .where((s) => s.extensionType == 'manga-provider')
        .toList();
    getInstalledRx(ItemType.manga).value = list;
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  Future<void> _fetchAvailable(ItemType type) async {
    final targetRepos = getReposRx(type).value;
    final targetType =
        type == ItemType.manga ? 'manga-provider' : 'onlinestream-provider';
    final List<Source> allSources = [];

    for (final repo in targetRepos) {
      try {
        final response = await _client.get(Uri.parse(repo.url.trim()));
        if (response.statusCode != 200) continue;

        final decoded = jsonDecode(response.body);
        final entries = decoded is List ? decoded : [decoded];

        for (final entry in entries) {
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);
          final extType = map['type']?.toString() ?? '';
          if (extType != targetType) continue;
          map['repo'] = repo.url;
          map['managerId'] = id;
          map['itemType'] = type.index;
          allSources.add(SeanimeSource.fromJson(map));
        }
      } catch (e) {
        Logger.log('Seanime fetchAvailable error: $e');
      }
    }

    getAvailableRx(type).value = allSources;
    saveCachedSources(type, allSources);
  }

  @override
  Future<void> fetchAnimeExtensions() => _fetchAvailable(ItemType.anime);

  @override
  Future<void> fetchMangaExtensions() => _fetchAvailable(ItemType.manga);

  @override
  Future<void> fetchNovelExtensions() async {}

  @override
  Future<void> installSource(Source source) async {
    var s = source is SeanimeSource
        ? source
        : SeanimeSource.fromJson(source.toJson());

    if ((s.payload == null || s.payload!.isEmpty) &&
        s.manifestUri != null &&
        s.manifestUri!.isNotEmpty) {
      final resp = await _client.get(Uri.parse(s.manifestUri!));
      if (resp.statusCode == 200) {
        final decoded = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
        if (s.repo != null) decoded['repo'] = s.repo;
        decoded['itemType'] = s.itemType?.index;
        s = SeanimeSource.fromJson(decoded);
      }
    }

    if ((s.payload == null || s.payload!.isEmpty) &&
        s.payloadUri != null &&
        s.payloadUri!.isNotEmpty) {
      final resp = await _client.get(Uri.parse(s.payloadUri!));
      if (resp.statusCode != 200) {
        throw Exception(
            'Failed to download Seanime payload: HTTP ${resp.statusCode}');
      }
      s.payload = resp.body;
    }

    if (s.payload == null || s.payload!.isEmpty) {
      throw Exception('Seanime extension payload is empty for ${s.name}');
    }

    s.managerId ??= id;
    _saveInstalled(s);
    await fetchInstalledAnimeExtensions();
    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final extId = source.id;
    if (extId == null || extId.isEmpty) return;
    _removeInstalled(extId);
    await fetchInstalledAnimeExtensions();
    await fetchInstalledMangaExtensions();
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }
}
