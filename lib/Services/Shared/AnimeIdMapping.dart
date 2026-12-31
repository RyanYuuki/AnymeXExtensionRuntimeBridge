import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../Network/SharedHttpClient.dart';

class AnimeTmdbResolution {
  final String tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;

  const AnimeTmdbResolution({
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
  });
}

class AnimeIdMapping {
  static http.Client get _client => SharedHttpClient.client;
  static const String _defaultTmdbApiKey = '439c478a771f35c05022f9feabcca01c';
  static final RegExp _animeIdPattern =
      RegExp(r'^(mal|kitsu|anilist|al):([1-9][0-9]*)$');
  static final RegExp _imdbIdPattern = RegExp(r'^tt[0-9]+$');

  static bool isAnimeId(String id) => _animeIdPattern.hasMatch(id.trim());

  static int? parseAniZipTmdbId(Object? data) {
    if (data is! Map) return null;
    final mappings = data['mappings'];
    if (mappings is! Map) return null;
    final raw = mappings['themoviedb_id'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  static Future<Map<String, dynamic>?> fetchAniZipMapping(String id) async {
    final match = _animeIdPattern.firstMatch(id.trim());
    if (match == null) return null;
    final number = int.tryParse(match[2]!);
    if (number == null) return null;
    final parameter = switch (match[1]) {
      'mal' => 'mal_id',
      'kitsu' => 'kitsu_id',
      _ => 'anilist_id',
    };
    try {
      final uri = Uri.https('api.ani.zip', '/mappings', {parameter: '$number'});
      final res = await _client.get(uri).timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  static AnimeTmdbResolution? parseAniZipResponse(
    Object? data, {
    int? flatEpisode,
  }) {
    if (data is! Map) return null;
    final tmdbId = parseAniZipTmdbId(data);
    if (tmdbId == null || tmdbId <= 0) return null;
    final mappings = data['mappings'];
    final type = (mappings is Map ? mappings['type'] : null) ?? data['type'];
    if (type is String && type.toUpperCase() == 'MOVIE') {
      return AnimeTmdbResolution(tmdbId: '$tmdbId', mediaType: 'movie');
    }
    if (flatEpisode == null || flatEpisode < 1) {
      return AnimeTmdbResolution(tmdbId: '$tmdbId', mediaType: 'tv');
    }
    final episodes = data['episodes'];
    if (episodes is! Map) {
      return AnimeTmdbResolution(tmdbId: '$tmdbId', mediaType: 'tv');
    }
    final row = episodes['$flatEpisode'] ?? episodes[flatEpisode];
    if (row is! Map) {
      return AnimeTmdbResolution(tmdbId: '$tmdbId', mediaType: 'tv');
    }
    final season = int.tryParse('${row['seasonNumber']}');
    final episode = int.tryParse('${row['episodeNumber']}');
    if (season == null || season < 1 || episode == null || episode < 1) {
      return AnimeTmdbResolution(tmdbId: '$tmdbId', mediaType: 'tv');
    }
    return AnimeTmdbResolution(
      tmdbId: '$tmdbId',
      mediaType: 'tv',
      season: season,
      episode: episode,
    );
  }

  static Future<AnimeTmdbResolution?> resolveAnimeToTmdb(
    String id, {
    int? flatEpisode,
  }) async {
    final data = await fetchAniZipMapping(id);
    return parseAniZipResponse(data, flatEpisode: flatEpisode);
  }

  static String? extractImdbIdFromAniZip(Object? data) {
    if (data is! Map) return null;
    final mappings = data['mappings'];
    if (mappings is! Map) return null;
    final raw = mappings['imdb_id']?.toString().trim();
    if (raw != null && _imdbIdPattern.hasMatch(raw)) {
      return raw;
    }
    return null;
  }

  static Future<({String tmdbId, String mediaType})?> imdbToTmdb(
    String imdbId, {
    String? apiKey,
  }) async {
    final trimmed = imdbId.trim();
    if (!_imdbIdPattern.hasMatch(trimmed)) return null;
    final key = (apiKey != null && apiKey.isNotEmpty)
        ? apiKey
        : _defaultTmdbApiKey;
    try {
      final uri = Uri.https(
        'api.themoviedb.org',
        '/3/find/$trimmed',
        {'api_key': key, 'external_source': 'imdb_id'},
      );
      final res = await _client.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      if (data is! Map) return null;
      final tvResults = data['tv_results'] as List? ?? [];
      if (tvResults.isNotEmpty && tvResults[0] is Map) {
        final id = tvResults[0]['id']?.toString();
        if (id != null && id.isNotEmpty) {
          return (tmdbId: id, mediaType: 'tv');
        }
      }
      final movieResults = data['movie_results'] as List? ?? [];
      if (movieResults.isNotEmpty && movieResults[0] is Map) {
        final id = movieResults[0]['id']?.toString();
        if (id != null && id.isNotEmpty) {
          return (tmdbId: id, mediaType: 'movie');
        }
      }
    } catch (_) {}
    return null;
  }
}
