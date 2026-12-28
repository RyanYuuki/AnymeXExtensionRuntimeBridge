import '../../../Models/Source.dart';

class CloudStreamSource extends Source {
  String? internalName;
  String? pluginUrl;
  String? jarUrl;
  bool hasSettings;

  CloudStreamSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType,
    super.repo,
    super.managerId,
    super.hasUpdate,
    super.supportsLatest = false,
    super.supportsPopular = false,
    this.internalName,
    this.pluginUrl,
    this.jarUrl,
    this.hasSettings = false,
  });

  factory CloudStreamSource.fromJson(Map<String, dynamic> json) {
    final language = json['language'] as String?;
    final rawVersion = json['version']?.toString() ?? json['versionLast']?.toString();
    final versionStr = (rawVersion != null && rawVersion.isNotEmpty) ? rawVersion : "1.0.0";

    return CloudStreamSource(
      id: json['id']?.toString().toLowerCase() ??
          json['name']?.toString().toLowerCase() ??
          '',
      name: json['name'],
      baseUrl: json['baseUrl'] ?? json['url'],
      lang: (language == null || language.trim().isEmpty) ? (json['lang'] ?? 'ALL') : language,
      iconUrl: json['iconUrl'],
      isNsfw: json['isNsfw'] ?? false,
      version: versionStr,
      versionLast: json['versionLast']?.toString() ?? versionStr,
      repo: json['repo'],
      managerId: json['managerId'] ?? 'cloudstream',
      hasUpdate: json['hasUpdate'] ?? false,
      supportsLatest: json['supportsLatest'] ?? json['hasMainPage'] ?? false,
      supportsPopular: json['supportsPopular'] ?? json['hasMainPage'] ?? false,
      itemType: ItemType.anime,
      jarUrl: json['jarUrl'] ?? json['jar'],
      internalName: json['internalName'] ?? json['name'],
      pluginUrl: json['pluginUrl'] ?? json['plugin'] ?? json['url'],
      hasSettings: json['hasSettings'] as bool? ?? false,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['internalName'] = internalName;
    map['plugin'] = pluginUrl;
    map['pluginUrl'] = pluginUrl;
    map['jarUrl'] = jarUrl;
    map['hasSettings'] = hasSettings;
    return map;
  }

  @override
  String get uniqueId => '${id}_$internalName';
}
