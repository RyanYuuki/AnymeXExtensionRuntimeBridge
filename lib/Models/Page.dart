class PageUrl {
  String url;
  Map<String, String>? headers;
  String? musicKey;

  PageUrl(this.url, {this.headers, this.musicKey});

  factory PageUrl.fromJson(Map<String, dynamic> json) {
    return PageUrl(
      json['url'].toString().trim(),
      headers: (json['headers'] as Map?)?.cast<String, String>(),
      musicKey: json['musicKey']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'headers': headers,
        if (musicKey != null) 'musicKey': musicKey,
      };
}
