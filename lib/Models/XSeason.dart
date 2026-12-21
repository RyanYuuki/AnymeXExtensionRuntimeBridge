class XSeason {
  String? seasonNumber;
  String? title;
  String? url;
  String? cover;
  String? banner;
  String? memo;

  XSeason({
    this.seasonNumber,
    this.title,
    this.url,
    this.cover,
    this.banner,
    this.memo,
  });

  factory XSeason.fromJson(Map<String, dynamic> json) {
    final rawNum = json['seasonNumber'] ?? json['season_number'] ?? json['season'];
    String? seasonStr;
    if (rawNum is num) {
      if (rawNum >= 0) {
        seasonStr = rawNum == rawNum.toInt()
            ? rawNum.toInt().toString()
            : rawNum.toString();
      }
    } else if (rawNum != null) {
      final s = rawNum.toString().trim();
      if (s.isNotEmpty) seasonStr = s;
    }

    return XSeason(
      seasonNumber: seasonStr,
      title: json['title']?.toString() ?? json['name']?.toString(),
      url: json['url']?.toString(),
      cover: json['cover']?.toString() ??
          json['thumbnail_url']?.toString() ??
          json['posterUrl']?.toString(),
      banner: json['banner']?.toString() ?? json['background_url']?.toString(),
      memo: json['memo']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        if (seasonNumber != null) 'seasonNumber': seasonNumber,
        if (title != null) 'title': title,
        if (url != null) 'url': url,
        if (cover != null) 'cover': cover,
        if (banner != null) 'banner': banner,
        if (memo != null) 'memo': memo,
      };
}
