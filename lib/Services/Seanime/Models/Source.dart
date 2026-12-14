import '../../../Models/Source.dart';

class SeanimeSource extends Source {
  String? manifestUri;
  String? payloadUri;
  String? payload;
  String? extensionType;
  Map<String, dynamic>? userConfig;

  SeanimeSource({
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
    super.isPrivate,
    super.supportsLatest,
    super.supportsPopular,
    this.manifestUri,
    this.payloadUri,
    this.payload,
    this.extensionType,
    this.userConfig,
  });

  factory SeanimeSource.fromJson(Map<String, dynamic> json) {
    final extType =
        json['extensionType']?.toString() ?? json['type']?.toString() ?? '';
    final itemType = json['itemType'] != null
        ? ItemType.values[json['itemType'] as int]
        : (extType == 'manga-provider' ? ItemType.manga : ItemType.anime);

    return SeanimeSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString() ?? '',
      lang: json['lang']?.toString() ?? 'all',
      isNsfw: json['isNSFW'] == true || json['isNsfw'] == true,
      iconUrl: json['icon']?.toString() ?? json['iconUrl']?.toString() ?? '',
      version: json['version']?.toString() ?? '1.0.0',
      versionLast: json['versionLast']?.toString(),
      itemType: itemType,
      hasUpdate: json['hasUpdate'] as bool?,
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString(),
      isPrivate: json['isPrivate'] as bool?,
      supportsLatest: false,
      supportsPopular: false,
      manifestUri:
          json['manifestURI']?.toString() ?? json['manifestUri']?.toString(),
      payloadUri:
          json['payloadURI']?.toString() ?? json['payloadUri']?.toString(),
      payload: json['payload']?.toString(),
      extensionType: extType,
      userConfig: json['userConfig'] is Map
          ? Map<String, dynamic>.from(json['userConfig'] as Map)
          : null,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['manifestURI'] = manifestUri;
    map['payloadURI'] = payloadUri;
    map['payload'] = payload;
    map['type'] = extensionType;
    map['extensionType'] = extensionType;
    if (userConfig != null) {
      map['userConfig'] = userConfig;
    }
    return map;
  }
}
