class PluginManifest {
  final String name;
  final String version;
  final String? description;
  final String? author;
  final List<PluginScraper> scrapers;
  final String repositoryUrl;

  PluginManifest({
    required this.name,
    required this.version,
    this.description,
    this.author,
    this.scrapers = const [],
    this.repositoryUrl = '',
  });

  factory PluginManifest.fromJson(Map<String, dynamic> json, {String repositoryUrl = ''}) {
    final rawScrapers = json['scrapers'] as List? ?? [];
    final scrapers = rawScrapers
        .whereType<Map>()
        .map((m) => PluginScraper.fromJson(Map<String, dynamic>.from(m), repositoryUrl: repositoryUrl))
        .toList();

    return PluginManifest(
      name: json['name']?.toString() ?? '',
      version: json['version']?.toString() ?? '1.0.0',
      description: json['description']?.toString(),
      author: json['author']?.toString(),
      scrapers: scrapers,
      repositoryUrl: repositoryUrl.isNotEmpty ? repositoryUrl : (json['repositoryUrl']?.toString() ?? ''),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'version': version,
        if (description != null) 'description': description,
        if (author != null) 'author': author,
        'scrapers': scrapers.map((s) => s.toJson()).toList(),
        'repositoryUrl': repositoryUrl,
      };
}

class PluginScraper {
  final String id;
  final String name;
  final String? description;
  final String version;
  final String filename;
  final List<String> supportedTypes;
  final bool enabled;
  final bool hasSettings;
  final String? logo;
  final List<String> contentLanguage;
  final List<String>? supportedPlatforms;
  final List<String>? disabledPlatforms;
  final List<String>? formats;
  final String repositoryUrl;
  String? sourceUrl;
  final List<PluginSettingField> settings;
  String? code;
  String? codeHash;

  List<String> get supportedMedia => supportedTypes;

  String get uid => repositoryUrl.isNotEmpty
      ? '${repositoryUrl.toLowerCase()}:$id'
      : id;

  PluginScraper({
    required this.id,
    required this.name,
    this.description,
    required this.version,
    required this.filename,
    this.supportedTypes = const ['movie', 'tv'],
    this.enabled = true,
    this.hasSettings = false,
    this.logo,
    this.contentLanguage = const [],
    this.supportedPlatforms,
    this.disabledPlatforms,
    this.formats,
    this.repositoryUrl = '',
    this.sourceUrl,
    this.settings = const [],
    this.code,
    this.codeHash,
  });

  bool supportsType(String type) {
    final norm = type.toLowerCase() == 'series' ? 'tv' : type.toLowerCase();
    return supportedTypes.map((t) => t.toLowerCase() == 'series' ? 'tv' : t.toLowerCase()).contains(norm);
  }

  bool supportsPlatform(String platform) {
    final p = platform.toLowerCase();
    final aliases = <String>{
      p,
      if (p == 'android' || p == 'ios') 'mobile',
      if (p == 'windows' || p == 'macos' || p == 'linux') 'desktop',
    };
    bool matches(String value) => aliases.contains(value.trim().toLowerCase());
    final allowed = supportedPlatforms == null || supportedPlatforms!.isEmpty || supportedPlatforms!.any(matches);
    final blocked = disabledPlatforms != null && disabledPlatforms!.any(matches);
    return allowed && !blocked;
  }

  factory PluginScraper.fromJson(Map<String, dynamic> json, {String repositoryUrl = ''}) {
    final rawSettings = json['settings'] as List? ?? [];
    final parsedSettings = rawSettings
        .whereType<Map>()
        .map((m) => PluginSettingField.fromJson(Map<String, dynamic>.from(m)))
        .toList();

    return PluginScraper(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString(),
      version: json['version']?.toString() ?? '1.0.0',
      filename: json['filename']?.toString() ?? '',
      supportedTypes: (json['supportedTypes'] as List?)?.map((e) => e.toString()).toList() ??
          (json['supportedMedia'] as List?)?.map((e) => e.toString()).toList() ??
          ['movie', 'tv'],
      enabled: json['enabled'] != false,
      hasSettings: json['hasSettings'] == true || parsedSettings.isNotEmpty,
      logo: json['logo']?.toString(),
      contentLanguage: (json['contentLanguage'] as List?)?.map((e) => e.toString()).toList() ?? [],
      supportedPlatforms: (json['supportedPlatforms'] as List?)?.map((e) => e.toString()).toList(),
      disabledPlatforms: (json['disabledPlatforms'] as List?)?.map((e) => e.toString()).toList(),
      formats: (json['formats'] as List?)?.map((e) => e.toString()).toList(),
      repositoryUrl: repositoryUrl.isNotEmpty ? repositoryUrl : (json['repositoryUrl']?.toString() ?? ''),
      sourceUrl: json['sourceUrl']?.toString() ?? json['url']?.toString(),
      settings: parsedSettings,
      code: json['code']?.toString(),
      codeHash: json['codeHash']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (description != null) 'description': description,
        'version': version,
        'filename': filename,
        'supportedTypes': supportedTypes,
        'enabled': enabled,
        'hasSettings': hasSettings,
        if (logo != null) 'logo': logo,
        'contentLanguage': contentLanguage,
        if (supportedPlatforms != null) 'supportedPlatforms': supportedPlatforms,
        if (disabledPlatforms != null) 'disabledPlatforms': disabledPlatforms,
        if (formats != null) 'formats': formats,
        'repositoryUrl': repositoryUrl,
        if (sourceUrl != null) 'sourceUrl': sourceUrl,
        'settings': settings.map((s) => s.toJson()).toList(),
        if (code != null) 'code': code,
        if (codeHash != null) 'codeHash': codeHash,
      };
}

class PluginRuntimeResult {
  final String title;
  final String? name;
  final String url;
  final String? quality;
  final String? size;
  final String? language;
  final String? provider;
  final String? type;
  final int? seeders;
  final int? peers;
  final String? infoHash;
  final Map<String, String>? headers;
  final List<PluginSubtitleResult>? subtitles;

  PluginRuntimeResult({
    required this.title,
    this.name,
    required this.url,
    this.quality,
    this.size,
    this.language,
    this.provider,
    this.type,
    this.seeders,
    this.peers,
    this.infoHash,
    this.headers,
    this.subtitles,
  });

  static String? _cleanString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.contains('[object')) return null;
    return trimmed;
  }

  static String? _validHttpUrl(Object? value) {
    final raw = value is Map ? value['url'] : value;
    final url = _cleanString(raw);
    if (url == null) return null;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return url;
  }

  static Map<String, String>? _sanitizeHeaders(Object? value) {
    if (value is! Map) return null;
    final result = <String, String>{};
    for (final entry in value.entries) {
      final k = _cleanString(entry.key?.toString());
      final v = _cleanString(entry.value?.toString());
      if (k != null && v != null && k.toLowerCase() != 'range') {
        result[k] = v;
      }
    }
    return result.isEmpty ? null : result;
  }

  static String? inferContainer(String url) {
    final lower = url.toLowerCase().split('?').first;
    if (lower.endsWith('.m3u8') || lower.contains('.m3u8')) return 'hls';
    if (lower.endsWith('.mpd')) return 'dash';
    if (lower.endsWith('.mp4')) return 'mp4';
    if (lower.endsWith('.mkv')) return 'mkv';
    if (lower.endsWith('.webm')) return 'webm';
    return null;
  }

  factory PluginRuntimeResult.fromJson(Map<String, dynamic> json) {
    final parsedHeaders = _sanitizeHeaders(json['headers']);

    List<PluginSubtitleResult>? parsedSubs;
    if (json['subtitles'] is List) {
      final subs = <PluginSubtitleResult>[];
      for (final item in (json['subtitles'] as List).whereType<Map>()) {
        final sub = PluginSubtitleResult.fromJson(Map<String, dynamic>.from(item));
        if (sub.url.isNotEmpty) subs.add(sub);
      }
      if (subs.isNotEmpty) parsedSubs = subs;
    }

    final validUrl = _validHttpUrl(json['url']) ?? '';
    final rawHash = _cleanString(json['infoHash']?.toString())?.toLowerCase();

    return PluginRuntimeResult(
      title: _cleanString(json['title']?.toString()) ??
          _cleanString(json['name']?.toString()) ??
          'Stream',
      name: _cleanString(json['name']?.toString()),
      url: validUrl,
      quality: _cleanString(json['quality']?.toString()),
      size: _cleanString(json['size']?.toString()),
      language: _cleanString(json['language']?.toString()),
      provider: _cleanString(json['provider']?.toString()),
      type: _cleanString(json['type']?.toString()) ??
          (validUrl.isNotEmpty ? inferContainer(validUrl) : null),
      seeders: int.tryParse(json['seeders']?.toString() ?? ''),
      peers: int.tryParse(json['peers']?.toString() ?? ''),
      infoHash: rawHash,
      headers: parsedHeaders,
      subtitles: parsedSubs,
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        if (name != null) 'name': name,
        'url': url,
        if (quality != null) 'quality': quality,
        if (size != null) 'size': size,
        if (language != null) 'language': language,
        if (provider != null) 'provider': provider,
        if (type != null) 'type': type,
        if (seeders != null) 'seeders': seeders,
        if (peers != null) 'peers': peers,
        if (infoHash != null) 'infoHash': infoHash,
        if (headers != null) 'headers': headers,
        if (subtitles != null) 'subtitles': subtitles!.map((s) => s.toJson()).toList(),
      };
}

class PluginSubtitleResult {
  final String url;
  final String language;
  final String? name;
  final Map<String, String>? headers;

  PluginSubtitleResult({
    required this.url,
    required this.language,
    this.name,
    this.headers,
  });

  factory PluginSubtitleResult.fromJson(Map<String, dynamic> json) {
    final validUrl = PluginRuntimeResult._validHttpUrl(json['url']) ?? '';
    final parsedHeaders = PluginRuntimeResult._sanitizeHeaders(json['headers']);

    return PluginSubtitleResult(
      url: validUrl,
      language: PluginRuntimeResult._cleanString(json['language']?.toString()) ?? 'Unknown',
      name: PluginRuntimeResult._cleanString(json['name']?.toString()),
      headers: parsedHeaders,
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'language': language,
        if (name != null) 'name': name,
        if (headers != null) 'headers': headers,
      };
}

class PluginSettingField {
  final String type;
  final String key;
  final String label;
  final String? description;
  final String? placeholder;
  final bool isPassword;
  final List<Map<String, String>> options;
  final dynamic defaultValue;

  PluginSettingField({
    required this.type,
    required this.key,
    required this.label,
    this.description,
    this.placeholder,
    this.isPassword = false,
    this.options = const [],
    this.defaultValue,
  });

  factory PluginSettingField.fromJson(Map<String, dynamic> json) {
    final rawOptions = json['options'] as List? ?? [];
    final options = rawOptions.whereType<Map>().map((m) {
      return {
        'label': m['label']?.toString() ?? '',
        'value': m['value']?.toString() ?? '',
      };
    }).toList();

    return PluginSettingField(
      type: json['type']?.toString() ?? 'info',
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      description: json['description']?.toString(),
      placeholder: json['placeholder']?.toString(),
      isPassword: json['isPassword'] == true,
      options: options,
      defaultValue: json['defaultValue'],
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        'key': key,
        'label': label,
        if (description != null) 'description': description,
        if (placeholder != null) 'placeholder': placeholder,
        'isPassword': isPassword,
        'options': options,
        if (defaultValue != null) 'defaultValue': defaultValue,
      };
}
