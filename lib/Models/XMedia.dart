import 'dart:convert';
import 'XEpisode.dart';
import 'XSeason.dart';

class XMedia {
  String? title;
  String? url;
  String? cover;
  String? banner;
  String? description;
  String? author;
  String? artist;
  List<String>? genre;
  List<String>? altTitles;
  int? status;
  String? language;
  String? originalLanguage;
  String? contentRating;
  Map<String, dynamic>? rating;
  List<Map<String, dynamic>>? externalLinks;
  List<Map<String, dynamic>>? extraInfo;
  Map<String, String>? trackers;
  Map<String, int?>? stats;
  String? readingMode;
  List<XMedia>? related;
  List<XSeason>? seasons;
  List<XEpisode>? episodes;

  XMedia({
    this.title,
    this.url,
    this.cover,
    this.banner,
    this.description,
    this.author,
    this.artist,
    this.genre,
    this.altTitles,
    this.status,
    this.language,
    this.originalLanguage,
    this.contentRating,
    this.rating,
    this.externalLinks,
    this.extraInfo,
    this.trackers,
    this.stats,
    this.readingMode,
    this.related,
    this.seasons,
    this.episodes,
  });

  factory XMedia.fromJson(Map<String, dynamic> json) {
    final parsedEpisodes = json['episodes'] != null
        ? (json['episodes'] as List)
            .map((e) => XEpisode.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <XEpisode>[];
    final parsedRelated = json['related'] is List
        ? (json['related'] as List)
            .whereType<Map>()
            .map((e) => XMedia.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : null;
    final parsedSeasons = json['seasons'] is List
        ? (json['seasons'] as List)
            .whereType<Map>()
            .map((e) => XSeason.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : null;
    final poster = json['cover'] ?? json['posterUrl'] ?? json['thumbnail_url'];

    return XMedia(
      title: json['title'] ?? json['name'],
      url: json['url'],
      cover: json['thumbnail_url'] ?? poster,
      banner: json['banner']?.toString(),
      description: json['description'],
      artist: json['artist'],
      author: json['author'],
      genre: json['genre'] != null ? List<String>.from(json['genre']) : [],
      altTitles: json['altTitles'] is List
          ? List<String>.from(json['altTitles'])
          : null,
      status: (json['status'] as num?)?.toInt(),
      language: json['language']?.toString(),
      originalLanguage: json['originalLanguage']?.toString(),
      contentRating: json['contentRating']?.toString(),
      rating: json['rating'] is Map
          ? Map<String, dynamic>.from(json['rating'] as Map)
          : null,
      externalLinks: json['externalLinks'] is List
          ? (json['externalLinks'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : null,
      extraInfo: json['extraInfo'] is List
          ? (json['extraInfo'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : null,
      trackers: json['trackers'] is Map
          ? (json['trackers'] as Map)
              .map((k, v) => MapEntry(k.toString(), v.toString()))
          : null,
      stats: json['stats'] is Map
          ? (json['stats'] as Map)
              .map((k, v) => MapEntry(k.toString(), (v as num?)?.toInt()))
          : null,
      readingMode: json['readingMode']?.toString(),
      related: parsedRelated,
      seasons: parsedSeasons,
      episodes: parsedEpisodes,
    );
  }

  factory XMedia.fromCs(Map<String, dynamic> json) {
    final String? mediaTitle = json['title'] ?? json['name'];

    final parsedEpisodes = json['episodes'] != null
        ? (json['episodes'] as List).map((e) {
            final epJson = Map<String, dynamic>.from(e);

            if (mediaTitle != null && mediaTitle.isNotEmpty) {
              final String? urlData = epJson['url'] ?? epJson['data'];
              if (urlData != null && urlData.trim().startsWith('{')) {
                try {
                  final decoded = jsonDecode(urlData);
                  if (decoded is Map<String, dynamic> &&
                      !decoded.containsKey('title')) {
                    decoded['title'] = mediaTitle;
                    final injected = jsonEncode(decoded);
                    epJson['url'] = injected;
                    if (epJson.containsKey('data')) {
                      epJson['data'] = injected;
                    }
                  }
                } catch (_) {}
              }
            }
            return XEpisode.fromCs(epJson);
          }).toList()
        : <XEpisode>[];

    return XMedia(
      title: json['title'],
      url: json['url'],
      cover: json['cover'] ?? json['thumbnail_url'],
      description: json['description'],
      artist: json['artist'],
      author: json['author'],
      genre: json['genre'] != null ? List<String>.from(json['genre']) : [],
      episodes: parsedEpisodes.isEmpty
          ? []
          : (parsedEpisodes[0].episodeNumber != '0') ||
                  (parsedEpisodes[0].episodeNumber != '1')
              ? parsedEpisodes.reversed.toList()
              : parsedEpisodes,
    );
  }

  factory XMedia.withUrl(String url) {
    return XMedia(
      title: '',
      url: url,
      cover: '',
      description: '',
      artist: '',
      author: '',
      genre: [],
      episodes: [],
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        'url': url,
        'cover': cover,
        if (banner != null) 'banner': banner,
        'description': description,
        'author': author,
        'artist': artist,
        'genre': genre,
        if (altTitles != null) 'altTitles': altTitles,
        if (status != null) 'status': status,
        if (language != null) 'language': language,
        if (originalLanguage != null) 'originalLanguage': originalLanguage,
        if (contentRating != null) 'contentRating': contentRating,
        if (rating != null) 'rating': rating,
        if (externalLinks != null) 'externalLinks': externalLinks,
        if (extraInfo != null) 'extraInfo': extraInfo,
        if (trackers != null) 'trackers': trackers,
        if (stats != null) 'stats': stats,
        if (readingMode != null) 'readingMode': readingMode,
        if (related != null)
          'related': related!.map((e) => e.toJson()).toList(),
        if (seasons != null)
          'seasons': seasons!.map((e) => e.toJson()).toList(),
        'episodes': episodes?.map((e) => e.toJson()).toList(),
      };
}
