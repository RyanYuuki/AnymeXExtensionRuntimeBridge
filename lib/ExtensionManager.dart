import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';

import 'Services/Aniyomi/AniyomiExtensions.dart';
import 'Services/Aniyomi/Models/Source.dart';
import 'Services/CloudStream/CloudStreamExtensions.dart';
import 'Services/Mangayomi/MangayomiExtensions.dart';
import 'Services/Sora/Models/Source.dart';
import 'Services/Sora/SoraExtensions.dart';
import 'Network/SharedHttpClient.dart';
import 'Settings/KvStore.dart';
import 'anymex_extension_runtime_bridge.dart';
import 'Logger.dart';

class ExtensionManager extends GetxController {
  static const Set<String> defaultSchemes = {
    'dar',
    'anymex',
    'sugoireads',
    'mangayomi',
    'cloudstreamrepo',
    'sora',
    'tachiyomi',
    'aniyomi',
    'anizen',
    'mihon',
    'lnreader',
    'kotatsu',
    'aidoku',
  };

  static const String _disabledManagersKey = 'disabled_extension_managers';

  final managers = <Extension>[].obs;
  final disabledManagerIds = <String>{}.obs;
  final bridgeType = BridgeType.sidecar.obs;

  bool isManagerEnabled(String managerId) =>
      !disabledManagerIds.contains(managerId);

  void _loadDisabledManagers() {
    try {
      final raw = getVal<String>(_disabledManagersKey);
      if (raw == null || raw.isEmpty) return;
      final list = (jsonDecode(raw) as List).map((e) => e.toString()).toSet();
      disabledManagerIds.assignAll(list);
    } catch (e) {
      Logger.log('Failed to load disabled managers: $e');
    }
  }

  Future<void> setManagerEnabled(String managerId, bool enabled) async {
    if (enabled) {
      disabledManagerIds.remove(managerId);
    } else {
      disabledManagerIds.add(managerId);
    }
    setVal(_disabledManagersKey, jsonEncode(disabledManagerIds.toList()));

    final manager = findById(managerId);
    if (manager == null) return;

    if (!enabled) {
      for (final type in ItemType.values) {
        manager.getInstalledRx(type).value = [];
        manager.getAvailableRx(type).value = [];
        manager.getRawAvailableRx(type).value = [];
      }
      _refreshAllAggregatedLists();
    } else {
      try {
        await manager.initialize().timeout(const Duration(seconds: 20));
      } catch (e, s) {
        Logger.log('Error initializing manager ${manager.id}: $e\n$s');
      }
      _refreshAllAggregatedLists();
    }
  }

  Set<String> get supportedSchemes => {
        ...defaultSchemes,
        for (final manager in managers)
          ...manager.schemes.map((s) => s.toLowerCase()),
      };

  static Set<String> get allSupportedSchemes =>
      Get.isRegistered<ExtensionManager>()
          ? Get.find<ExtensionManager>().supportedSchemes
          : defaultSchemes;


  void setBridgeType(BridgeType type) {
    bridgeType.value = type;
    BridgeDispatcher().setMode(type);
  }

  final installedAnimeExtensions = <Source>[].obs;
  final installedMangaExtensions = <Source>[].obs;
  final installedNovelExtensions = <Source>[].obs;

  final availableAnimeExtensions = <Source>[].obs;
  final availableMangaExtensions = <Source>[].obs;
  final availableNovelExtensions = <Source>[].obs;

  final _workers = <Worker>[];
  final _pendingAggregations = <ItemType>{};
  final _lastInstalledSignatures = <String, String>{};
  Timer? _aggregateTimer;

  @override
  void onInit() {
    super.onInit();
    _loadDisabledManagers();
    _initDefaultManagers();
  }

  Future<void> _initDefaultManagers() async {
    await RepoStore.migrateLegacyRepos();
    await AnymeXRuntimeBridge.checkAndInitialize();

    await _registerAndInitializeManagers([
      SoraExtensions(),
      MangayomiExtensions(),
      LegadoExtensions(),
      LnReaderExtensions(),
      StremioExtensions(),
      NuvioPluginExtensions(),
      SeanimeExtensions(),
      AidokuExtensions(),
      YorinExtensions(),
      VegaExtensions(),
    ]);

    await onRuntimeBridgeInitialization();
  }

  Future<void> onRuntimeBridgeInitialization({
    bool force = false,
    Function(String managerId)? onManagerInitializing,
  }) async {
    final isAnymeXRuntimeHostLoaded = await AnymeXRuntimeBridge.isLoaded();
    if (isAnymeXRuntimeHostLoaded) {
      await _registerAndInitializeManagers(
        [
          if (Platform.isAndroid) ...[
            AniyomiExtensions(),
            TsundokuExtensions(),
            CloudStreamExtensions(),
            KotatsuExtensions(),
            ShosetsuExtensions(),
            IReaderExtensions(),
          ] else if (Platform.isWindows ||
              Platform.isLinux ||
              Platform.isMacOS ||
              Platform.isIOS) ...[
            DesktopAniyomiExtensions(),
            DesktopTsundokuExtensions(),
            DesktopCloudStreamExtensions(),
            DesktopKotatsuExtensions(),
            ShosetsuExtensions(),
            IReaderExtensions(),
          ],
        ],
        insertAtStart: true,
        force: force,
        onManagerInitializing: onManagerInitializing,
      );
    }
  }

  Future<void> _registerAndInitializeManagers(
    List<Extension> newManagers, {
    bool insertAtStart = false,
    bool force = false,
    Function(String managerId)? onManagerInitializing,
  }) async {
    bool listChanged = false;
    int insertIndex = 0;
    final toInitialize = <Extension>[];

    for (final manager in newManagers) {
      final existingManager = managers
          .firstWhereOrNull((m) => m.runtimeType == manager.runtimeType);

      if (existingManager != null && !force) continue;

      if (existingManager == null) {
        if (insertAtStart) {
          managers.insert(insertIndex++, manager);
        } else {
          managers.add(manager);
        }
        listChanged = true;

        for (final type in ItemType.values) {
          final sigKey = '${manager.id}_${type.name}';
          _lastInstalledSignatures[sigKey] = _installedSignature(
            manager.getInstalledRx(type).value,
          );
          _workers.addAll([
            ever(
              manager.getInstalledRx(type),
              (List<Source> list) {
                final sig = _installedSignature(list);
                if (_lastInstalledSignatures[sigKey] != sig) {
                  _lastInstalledSignatures[sigKey] = sig;
                  manager.saveCachedInstalled(type, list);
                }
                _scheduleAggregatedUpdate(type);
              },
            ),
            ever(
              manager.getAvailableRx(type),
              (_) => _scheduleAggregatedUpdate(type),
            ),
          ]);
        }
      }

      final target = existingManager ?? manager;
      if (isManagerEnabled(target.id)) {
        toInitialize.add(target);
      }
    }

    const batchSize = 3;
    for (var i = 0; i < toInitialize.length; i += batchSize) {
      final batch = toInitialize.skip(i).take(batchSize).toList();
      await Future.wait(batch.map((target) async {
        onManagerInitializing?.call(target.id);
        try {
          await target.initialize().timeout(const Duration(seconds: 20));
        } catch (e, s) {
          Logger.log('Error initializing manager ${target.id}: $e\n$s');
        }
      }));
    }

    if (listChanged) {
      _refreshAllAggregatedLists();
    }
  }

  @override
  void onClose() {
    _aggregateTimer?.cancel();
    for (final worker in _workers) {
      worker.dispose();
    }
    super.onClose();
  }

  String _installedSignature(List<Source> list) =>
      list.map((s) => '${s.id}:${s.version}:${s.hasUpdate}').join('|');

  void _scheduleAggregatedUpdate(ItemType type) {
    _pendingAggregations.add(type);
    _aggregateTimer?.cancel();
    _aggregateTimer = Timer(const Duration(milliseconds: 200), () {
      for (final pendingType in _pendingAggregations) {
        _updateAggregatedLists(pendingType);
      }
      _pendingAggregations.clear();
    });
  }

  void _refreshAllAggregatedLists() {
    for (final type in ItemType.values) {
      _updateAggregatedLists(type);
    }
  }

  void _updateAggregatedLists(ItemType type) {
    final enabledManagers =
        managers.where((m) => isManagerEnabled(m.id)).toList();
    final installedList =
        enabledManagers.expand((m) => m.getInstalledRx(type).value).toList();
    final availableList =
        enabledManagers.expand((m) => m.getAvailableRx(type).value).toList();

    switch (type) {
      case ItemType.anime:
        installedAnimeExtensions.assignAll(installedList);
        availableAnimeExtensions.assignAll(availableList);
        break;
      case ItemType.manga:
        installedMangaExtensions.assignAll(installedList);
        availableMangaExtensions.assignAll(availableList);
        break;
      case ItemType.novel:
        installedNovelExtensions.assignAll(installedList);
        availableNovelExtensions.assignAll(availableList);
        break;
    }
  }

  Future<void> refreshExtensions({bool refreshAvailableSource = false}) async {
    if (!refreshAvailableSource) {
      _refreshAllAggregatedLists();
      return;
    }

    SharedHttpClient.clearCache();
    StremioHttpClient.clearCache();

    const batchSize = 3;
    final list = managers.toList();
    for (var i = 0; i < list.length; i += batchSize) {
      final batch = list.skip(i).take(batchSize).toList();
      final futures = <Future>[];
      for (final manager in batch) {
        if (manager.supportsAnime) {
          futures.add(
            manager.fetchAnimeExtensions().then((_) => manager.markRepoFetched(ItemType.anime)),
          );
        }
        if (manager.supportsManga) {
          futures.add(
            manager.fetchMangaExtensions().then((_) => manager.markRepoFetched(ItemType.manga)),
          );
        }
        if (manager.supportsNovel) {
          futures.add(
            manager.fetchNovelExtensions().then((_) => manager.markRepoFetched(ItemType.novel)),
          );
        }
      }
      await Future.wait(futures);
    }
    _refreshAllAggregatedLists();
  }

  Future<void> refreshManagerType(
    String managerId,
    ItemType type, {
    bool refreshAvailableSource = true,
    bool refreshInstalledSource = true,
  }) async {
    final manager = findById(managerId);
    if (manager == null) return;

    final futures = <Future>[];

    if (refreshInstalledSource) {
      futures.add(_refreshInstalledForType(manager, type));
    }
    if (refreshAvailableSource) {
      SharedHttpClient.clearCache();
      StremioHttpClient.clearCache();
      futures.add(_refreshAvailableForType(manager, type));
    }

    await Future.wait(futures);
    _updateAggregatedLists(type);
  }

  Future<void> _refreshInstalledForType(
      Extension manager, ItemType type) async {
    switch (type) {
      case ItemType.anime:
        if (manager.supportsAnime) {
          await manager.fetchInstalledAnimeExtensions();
        }
        break;
      case ItemType.manga:
        if (manager.supportsManga) {
          await manager.fetchInstalledMangaExtensions();
        }
        break;
      case ItemType.novel:
        if (manager.supportsNovel) {
          await manager.fetchInstalledNovelExtensions();
        }
        break;
    }
  }

  Future<void> _refreshAvailableForType(
      Extension manager, ItemType type) async {
    switch (type) {
      case ItemType.anime:
        if (manager.supportsAnime) {
          await manager.fetchAnimeExtensions();
          manager.markRepoFetched(ItemType.anime);
        }
        break;
      case ItemType.manga:
        if (manager.supportsManga) {
          await manager.fetchMangaExtensions();
          manager.markRepoFetched(ItemType.manga);
        }
        break;
      case ItemType.novel:
        if (manager.supportsNovel) {
          await manager.fetchNovelExtensions();
          manager.markRepoFetched(ItemType.novel);
        }
        break;
    }
  }

  T? find<T extends Extension>() {
    for (final manager in managers) {
      if (manager is T) return manager;
    }
    return null;
  }

  T get<T extends Extension>() {
    final result = find<T>();
    if (result == null) {
      throw Exception(
        'Extension manager of type $T not registered\n'
        'Perhaps $T is not supported on ${Platform.operatingSystem}?',
      );
    }
    return result;
  }

  Extension? findById(String id) {
    final normalized = id.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    final canonical = RepoStore.canonicalManagerId(normalized);
    return managers.firstWhereOrNull((m) =>
            m.id.toLowerCase() == normalized ||
            m.canonicalId == canonical) ??
        managers.firstWhereOrNull((m) => m.name.toLowerCase() == normalized);
  }

  Future<void> addRepo(String url, ItemType type, String managerId) async {
    final manager = findById(managerId);
    if (manager != null) {
      await manager.addRepo(url, type);
      _updateAggregatedLists(type);
    }
  }

  Future<void> addRepos(
      List<String> urls, ItemType type, String managerId) async {
    final manager = findById(managerId);
    if (manager == null) return;

    final validUrls = urls.map((u) => u.trim()).where((u) => u.isNotEmpty);
    for (final url in validUrls) {
      await manager.addRepo(url, type);
    }
    _updateAggregatedLists(type);
  }

  Future<void> removeRepo(Repo repo, ItemType type) async {
    final manager = findById(repo.managerId ?? '');
    if (manager != null) {
      await manager.removeRepo(repo.url, type);
      manager.purgeRepoFromAvailable(repo.url, type);
      _updateAggregatedLists(type);
    }
  }

  List<Repo> getAllRepos(ItemType type) =>
      managers.expand((m) => m.getReposRx(type).value).toList();

  Rx<List<Repo>> getReposRx(ItemType type, String managerId) =>
      findById(managerId)?.getReposRx(type) ?? Rx<List<Repo>>([]);

  Future<void> updateAll() async {
    final updateTasks = <Future>[];

    for (final type in ItemType.values) {
      for (final src in _getInstalledList(type)) {
        if (src.hasUpdate ?? false) {
          updateTasks.add(SourceExecution(src).update());
        }
      }
    }

    await Future.wait(updateTasks);
  }

  List<Source> _getInstalledList(ItemType type) {
    switch (type) {
      case ItemType.anime:
        return installedAnimeExtensions;
      case ItemType.manga:
        return installedMangaExtensions;
      case ItemType.novel:
        return installedNovelExtensions;
    }
  }
}

extension SourceExecution on Source {
  SourceMethods get methods {
    if (this is SourceMethods) return this as SourceMethods;
    return getSourceManager(this).createSourceMethods(this);
  }

  String get extensionType => getSourceManager(this).id;

  String get managerIcon => getSourceManager(this).icon;

  Future<void> install() async => getSourceManager(this).installSource(this);
  Future<void> uninstall() async =>
      getSourceManager(this).uninstallSource(this);
  Future<void> update() async => getSourceManager(this).updateSource(this);

  Future<void> cancelRequest(String token) async =>
      getSourceManager(this).cancelRequest(token);
}

Extension getSourceManager(Source source) {
  final em = Get.find<ExtensionManager>();

  if (source.managerId != null && source.managerId!.isNotEmpty) {
    final manager = em.findById(source.managerId!);
    if (manager != null) return manager;
  }

  if (source is TsundokuSource) {
    return em.findById('tsundoku') ?? em.findById('tsundoku-desktop')!;
  }
  if (source is SeanimeSource) return em.findById('seanime')!;
  if (source is ShosetsuSource) return em.findById('shosetsu')!;
  if (source is AidokuSource) return em.findById('aidoku')!;
  if (source is ASource) {
    return em.findById('aniyomi') ?? em.findById('aniyomi-desktop')!;
  }
  if (source is MSource) return em.findById('mangayomi')!;
  if (source is SSource) return em.findById('sora')!;
  if (source is CloudStreamSource) {
    return em.findById('cloudstream') ?? em.findById('cloudstream-desktop')!;
  }
  if (source is KotatsuSource) {
    return em.findById('kotatsu') ?? em.findById('kotatsu-desktop')!;
  }
  if (source is LegadoSource) return em.findById('legado')!;
  if (source is LSource) return em.findById('lnreader')!;

  final repoUrl = (source.repo ?? source.baseUrl ?? '').toLowerCase();
  if (repoUrl.contains('nuvio')) {
    final m = em.findById('nuvio');
    if (m != null) {
      source.managerId ??= 'nuvio';
      return m;
    }
  }
  if (repoUrl.contains('strem') || repoUrl.contains('torrentio')) {
    final m = em.findById('stremio');
    if (m != null) {
      source.managerId ??= 'stremio';
      return m;
    }
  }

  final nuvioMgr = em.findById('nuvio');
  if (nuvioMgr is NuvioPluginExtensions) {
    if (nuvioMgr.allInstalledScrapers.any((s) => s.id.toLowerCase() == (source.id ?? '').toLowerCase())) {
      source.managerId ??= 'nuvio';
      return nuvioMgr;
    }
  }

  return em.findById('mangayomi')!;
}

