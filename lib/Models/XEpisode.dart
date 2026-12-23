String? _firstNonBlankString(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key]?.toString();
    if (value != null && value.trim().isNotEmpty) return value;
  }
  return null;
}

bool? _parseOptionalBool(dynamic value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  final normalized = value.toString().trim().toLowerCase();
  if (normalized.isEmpty) return null;
  if (normalized == 'true' || normalized == '1' || normalized == 'yes') {
    return true;
  }
  if (normalized == 'false' || normalized == '0' || normalized == 'no') {
    return false;
  }
  return null;
}

String _normalizeSeasonValue(dynamic raw) {
  if (raw == null) return '';
  if (raw is num) {
    return raw == raw.toInt() ? raw.toInt().toString() : raw.toString();
  }
  return raw.toString().trim();
}

class XEpisode {
  String? url;
  String? name;
  String? dateUpload;
  String? scanlator;
  List<String>? scanlators;
  String? thumbnail;
  String? description;
  String? memo;
  bool? filler;
  String episodeNumber;
  String? volume;
  String? number;
  String? language;
  String? contentAccess;
  int? unlockAt;
  String? note;
  bool? hasMusic;
  Map<String, int?>? stats;
  Map<String, String>? sortMap;

  XEpisode({
    this.url,
    this.name,
    this.dateUpload,
    this.scanlator,
    this.scanlators,
    this.thumbnail,
    this.description,
    this.memo,
    this.filler,
    this.volume,
    this.number,
    this.language,
    this.contentAccess,
    this.unlockAt,
    this.note,
    this.hasMusic,
    this.stats,
    this.sortMap,
    required this.episodeNumber,
  });

  factory XEpisode.fromJson(Map<String, dynamic> json) {
    final rawNumber = json['number']?.toString();
    double? episodeNum =
        double.tryParse(json['episodeNumber']?.toString() ?? '') ??
            double.tryParse(json['episode_number']?.toString() ?? '') ??
            double.tryParse(rawNumber ?? '');

    String episodeStr;
    if (episodeNum != null && episodeNum != -1) {
      episodeStr = episodeNum == episodeNum.toInt()
          ? episodeNum.toInt().toString()
          : episodeNum.toString();
    } else if (rawNumber != null &&
        rawNumber.isNotEmpty &&
        rawNumber != 'nan') {
      episodeStr = rawNumber;
    } else if (episodeNum != null) {
      episodeStr = episodeNum == episodeNum.toInt()
          ? episodeNum.toInt().toString()
          : episodeNum.toString();
    } else {
      episodeStr = '';
    }

    final parsedScanlators = json['scanlators'] is List
        ? List<String>.from(json['scanlators'])
        : null;

    return XEpisode(
      url: json['url'],
      name: json['name'],
      dateUpload: json['dateUpload']?.toString() ??
          json['date_upload']?.toString() ??
          '',
      scanlator: json['scanlator'] ??
          (parsedScanlators != null && parsedScanlators.isNotEmpty
              ? parsedScanlators.join(', ')
              : null),
      scanlators: parsedScanlators,
      thumbnail: _firstNonBlankString(
        json,
        ['thumbnail', 'preview_url', 'previewUrl'],
      ),
      description: _firstNonBlankString(json, ['description', 'summary']),
      memo: _firstNonBlankString(json, ['memo', 'description', 'summary']),
      filler: _parseOptionalBool(json['filler'] ?? json['fillermark']),
      volume: json['volume']?.toString(),
      number: rawNumber,
      language: json['language']?.toString(),
      contentAccess: json['contentAccess']?.toString(),
      unlockAt: (json['unlockAt'] as num?)?.toInt(),
      note: json['note']?.toString(),
      hasMusic: json['hasMusic'] as bool?,
      stats: json['stats'] is Map
          ? (json['stats'] as Map)
              .map((k, v) => MapEntry(k.toString(), (v as num?)?.toInt()))
          : null,
      episodeNumber: episodeStr,
      sortMap: json['sortMap'] is Map
          ? (json['sortMap'] as Map).map(
              (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
            )
          : {
              "season": _normalizeSeasonValue(
                json['season'] ?? json['seasonNumber'] ?? json['season_number'],
              ),
            },
    );
  }

  factory XEpisode.fromCs(Map<String, dynamic> json) {
    return XEpisode(
        url: json['dataUrl'] ?? json['url'],
        name: json['name'],
        dateUpload: json['dateUpload']?.toString() ??
            json['date_upload']?.toString() ??
            '',
        scanlator: json['scanlator'],
        thumbnail: _firstNonBlankString(
              json,
              ['thumbnail', 'posterUrl', 'preview_url', 'previewUrl'],
            ) ??
            json['extraData']?['thumbnail']?.toString(),
        description: _firstNonBlankString(json, ['description', 'summary']),
        memo: _firstNonBlankString(json, ['memo', 'description', 'summary']),
        filler: _parseOptionalBool(json['filler'] ?? json['fillermark']),
        episodeNumber: json['episodeNumber']?.toString() ??
            json['episode']?.toString() ??
            '1',
        sortMap: {
          "season": json['extraData']?['season']?.toString() ?? '',
          "type": json['extraData']?['episodeGroup']?.toString() ?? ''
        });
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'name': name,
        'dateUpload': dateUpload,
        'scanlator': scanlator,
        if (scanlators != null) 'scanlators': scanlators,
        'thumbnail': thumbnail,
        'description': description,
        if (memo != null) 'memo': memo,
        'filler': filler,
        'episodeNumber': episodeNumber,
        if (volume != null) 'volume': volume,
        if (number != null) 'number': number,
        if (language != null) 'language': language,
        if (contentAccess != null) 'contentAccess': contentAccess,
        if (unlockAt != null) 'unlockAt': unlockAt,
        if (note != null) 'note': note,
        if (hasMusic != null) 'hasMusic': hasMusic,
        if (stats != null) 'stats': stats,
        if (sortMap != null) 'sortMap': sortMap,
      };

  static int compareByEpisodeNumber(XEpisode a, XEpisode b) {
    final aNum = double.tryParse(a.episodeNumber);
    final bNum = double.tryParse(b.episodeNumber);

    if (aNum != null && bNum != null) {
      return aNum.compareTo(bNum);
    }
    if (aNum != null) return -1;
    if (bNum != null) return 1;
    return 0;
  }
}
