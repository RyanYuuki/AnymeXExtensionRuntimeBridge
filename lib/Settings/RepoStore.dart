import 'dart:convert';

import 'package:isar_community/isar.dart';

import '../Logger.dart';
import '../anymex_extension_runtime_bridge.dart';
import 'KvStore.dart';

part 'RepoStore.g.dart';

@collection
class RepoEntry {
  Id id = Isar.autoIncrement;

  @Index(unique: true, replace: true)
  late String key;

  @Index()
  late String managerId;

  @Index()
  late String typeName;

  late String url;

  String? name;
  String? iconUrl;
  String? extensions;
  int addedAtMs = 0;

  Repo toRepo() => Repo(
        url: url,
        name: name,
        iconUrl: Extension.resolveRepoIconUrl(url, explicitIconUrl: iconUrl),
        extensions: extensions,
        managerId: managerId,
      );
}

class RepoStore {
  static const String _migrationFlagKey = 'repos_migrated_to_isar_v1';

  static Isar? get _isar {
    try {
      return AnymeXExtensionBridge.context.isar;
    } catch (_) {
      return null;
    }
  }

  static String canonicalManagerId(String id) {
    final lower = id.trim().toLowerCase();
    if (lower.endsWith('-desktop')) {
      return lower.substring(0, lower.length - '-desktop'.length);
    }
    return lower;
  }

  static String normalizeRepoUrl(String rawUrl) {
    var trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    final hashIdx = trimmed.indexOf('#');
    if (hashIdx >= 0) {
      trimmed = trimmed.substring(0, hashIdx);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return trimmed.replaceAll(RegExp(r'/+$'), '');
    }
    final normalizedPath = uri.path.replaceAll(RegExp(r'/+$'), '');
    return uri
        .replace(
          scheme: uri.scheme.toLowerCase(),
          host: uri.host.toLowerCase(),
          path: normalizedPath,
        )
        .toString();
  }

  static String buildKey(String managerId, ItemType type, String url) {
    final canonical = canonicalManagerId(managerId);
    final normalized = normalizeRepoUrl(url).toLowerCase();
    return '$canonical|${type.name}|$normalized';
  }

  static List<Repo> getRepos(String managerId, ItemType type) {
    final isar = _isar;
    if (isar == null) return [];
    try {
      final canonical = canonicalManagerId(managerId);
      final entries = isar.repoEntrys
          .filter()
          .managerIdEqualTo(canonical)
          .and()
          .typeNameEqualTo(type.name)
          .sortByAddedAtMs()
          .findAllSync();
      return entries.map((e) => e.toRepo()).toList();
    } catch (e) {
      Logger.log('RepoStore.getRepos failed for $managerId (${type.name}): $e');
      return [];
    }
  }

  static Future<void> putRepo(
    Repo repo,
    ItemType type, {
    String? managerId,
  }) async {
    await putRepos([repo], type, managerId: managerId);
  }

  static Future<void> putRepos(
    List<Repo> repos,
    ItemType type, {
    String? managerId,
  }) async {
    final isar = _isar;
    if (isar == null || repos.isEmpty) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final entries = <RepoEntry>[];
      for (final repo in repos) {
        final rawUrl = repo.url.trim();
        if (rawUrl.isEmpty) continue;
        final canonical =
            canonicalManagerId(managerId ?? repo.managerId ?? '');
        if (canonical.isEmpty) continue;
        final key = buildKey(canonical, type, rawUrl);
        final entry = RepoEntry()
          ..key = key
          ..managerId = canonical
          ..typeName = type.name
          ..url = rawUrl
          ..name = repo.name
          ..iconUrl = Extension.resolveRepoIconUrl(
            rawUrl,
            explicitIconUrl: repo.iconUrl,
          )
          ..extensions = repo.extensions
          ..addedAtMs = now;
        entries.add(entry);
      }
      if (entries.isEmpty) return;
      await isar.writeTxn(() async {
        await isar.repoEntrys.putAllByKey(entries);
      });
    } catch (e) {
      Logger.log('RepoStore.putRepos failed for ${type.name}: $e');
    }
  }

  static Future<void> replaceRepos(
    List<Repo> repos,
    ItemType type, {
    required String managerId,
  }) async {
    final isar = _isar;
    if (isar == null) return;
    try {
      final canonical = canonicalManagerId(managerId);
      final now = DateTime.now().millisecondsSinceEpoch;
      final entries = <RepoEntry>[];
      final seenKeys = <String>{};
      for (final repo in repos) {
        final rawUrl = repo.url.trim();
        if (rawUrl.isEmpty) continue;
        final key = buildKey(canonical, type, rawUrl);
        if (!seenKeys.add(key)) continue;
        entries.add(
          RepoEntry()
            ..key = key
            ..managerId = canonical
            ..typeName = type.name
            ..url = rawUrl
            ..name = repo.name
            ..iconUrl = Extension.resolveRepoIconUrl(
              rawUrl,
              explicitIconUrl: repo.iconUrl,
            )
            ..extensions = repo.extensions
            ..addedAtMs = now,
        );
      }
      await isar.writeTxn(() async {
        await isar.repoEntrys
            .filter()
            .managerIdEqualTo(canonical)
            .and()
            .typeNameEqualTo(type.name)
            .deleteAll();
        if (entries.isNotEmpty) {
          await isar.repoEntrys.putAllByKey(entries);
        }
      });
    } catch (e) {
      Logger.log(
          'RepoStore.replaceRepos failed for $managerId (${type.name}): $e');
    }
  }

  static Future<void> deleteRepo(
    String repoUrl,
    ItemType type, {
    required String managerId,
  }) async {
    final isar = _isar;
    if (isar == null) return;
    try {
      final canonical = canonicalManagerId(managerId);
      final key = buildKey(canonical, type, repoUrl);
      await isar.writeTxn(() async {
        final deleted = await isar.repoEntrys.deleteByKey(key);
        if (!deleted) {
          final existing = await isar.repoEntrys
              .filter()
              .managerIdEqualTo(canonical)
              .and()
              .typeNameEqualTo(type.name)
              .findAll();
          final idsToDelete = existing
              .where((e) => Extension.isMatchingRepoUrl(e.url, repoUrl))
              .map((e) => e.id)
              .toList();
          if (idsToDelete.isNotEmpty) {
            await isar.repoEntrys.deleteAll(idsToDelete);
          }
        }
      });
    } catch (e) {
      Logger.log(
          'RepoStore.deleteRepo failed for $managerId (${type.name}): $e');
    }
  }

  static Future<void> migrateLegacyRepos() async {
    final isar = _isar;
    if (isar == null) return;
    final alreadyMigrated = KvStore.get<bool>(_migrationFlagKey) ?? false;
    if (alreadyMigrated) return;

    const legacyManagerIds = [
      'aniyomi',
      'aniyomi-desktop',
      'cloudstream',
      'cloudstream-desktop',
      'kotatsu',
      'kotatsu-desktop',
      'mangayomi',
      'sora',
      'lnreader',
      'legado',
      'stremio',
      'nuvio',
      'aidoku',
      'seanime',
      'shosetsu',
      'tsundoku',
      'tsundoku-desktop',
    ];

    try {
      final entries = <RepoEntry>[];
      final seenKeys = <String>{};
      final now = DateTime.now().millisecondsSinceEpoch;

      void addFromRaw(dynamic raw, String managerId, ItemType type) {
        if (raw is! List) return;
        final canonical = canonicalManagerId(managerId);
        for (final item in raw) {
          try {
            Repo? repo;
            if (item is String) {
              final trimmed = item.trim();
              if (trimmed.isEmpty) continue;
              if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
                final decoded = jsonDecode(trimmed);
                if (decoded is Map) {
                  repo = Repo.fromJson(Map<String, dynamic>.from(decoded));
                }
              } else if (trimmed.startsWith('http://') ||
                  trimmed.startsWith('https://')) {
                repo = Repo(url: trimmed, managerId: canonical);
              }
            } else if (item is Map) {
              repo = Repo.fromJson(Map<String, dynamic>.from(item));
            }
            if (repo == null || repo.url.trim().isEmpty) continue;
            final key = buildKey(canonical, type, repo.url);
            if (!seenKeys.add(key)) continue;
            entries.add(
              RepoEntry()
                ..key = key
                ..managerId = canonical
                ..typeName = type.name
                ..url = repo.url.trim()
                ..name = repo.name
                ..iconUrl = Extension.resolveRepoIconUrl(
                  repo.url,
                  explicitIconUrl: repo.iconUrl,
                )
                ..extensions = repo.extensions
                ..addedAtMs = now,
            );
          } catch (_) {}
        }
      }

      for (final mId in legacyManagerIds) {
        for (final type in ItemType.values) {
          addFromRaw(KvStore.get('$mId${type.name}Repos'), mId, type);
          if (mId == 'aniyomi') {
            addFromRaw(KvStore.get('aniyomi${type.name}ReposV2'), mId, type);
          }
        }
      }

      addFromRaw(
        KvStore.get('desktopCloudstreamAnimeRepos'),
        'cloudstream',
        ItemType.anime,
      );
      addFromRaw(
        KvStore.get('cloudstreamAnimeRepos'),
        'cloudstream',
        ItemType.anime,
      );

      if (entries.isNotEmpty) {
        await isar.writeTxn(() async {
          await isar.repoEntrys.putAllByKey(entries);
        });
      }
      await KvStore.set(_migrationFlagKey, true);
    } catch (e) {
      Logger.log('RepoStore.migrateLegacyRepos failed: $e');
    }
  }
}
