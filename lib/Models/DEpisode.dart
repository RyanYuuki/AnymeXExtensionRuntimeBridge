class DEpisode {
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

  DEpisode({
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

  factory DEpisode.fromJson(Map<String, dynamic> json) {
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

    return DEpisode(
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
      thumbnail: json['thumbnail']?.toString(),
      description: json['description'],
      memo: json['memo']?.toString() ?? json['description']?.toString(),
      filler: json['filler'],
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
      sortMap: json['sortMap'] != null
          ? Map<String, String>.from(json['sortMap'])
          : {
              "season": json['season']?.toString() ?? '',
            },
    );
  }

  factory DEpisode.fromCs(Map<String, dynamic> json) {
    return DEpisode(
        url: json['dataUrl'] ?? json['url'],
        name: json['name'],
        dateUpload: json['dateUpload']?.toString() ??
            json['date_upload']?.toString() ??
            '',
        scanlator: json['scanlator'],
        thumbnail: json['thumbnail'] ??
            json['posterUrl'] ??
            json['extraData']?['thumbnail'],
        description: json['description'],
        memo: json['memo']?.toString() ?? json['description']?.toString(),
        filler: json['filler'],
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

  static int compareByEpisodeNumber(DEpisode a, DEpisode b) {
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
