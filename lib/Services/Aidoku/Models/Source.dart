import '../../../Models/Source.dart';

class AidokuSource extends Source {
  String? aixUrl;
  String? wasmPath;
  Map<String, dynamic>? sourceJson;
  List<Map<String, dynamic>>? listings;

  AidokuSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType = ItemType.manga,
    super.repo,
    super.managerId,
    super.hasUpdate,
    super.isPrivate,
    super.supportsLatest,
    super.supportsPopular,
    this.aixUrl,
    this.wasmPath,
    this.sourceJson,
    this.listings,
  });

  factory AidokuSource.fromJson(Map<String, dynamic> json) {
    final rawListings = json['listings'];
    List<Map<String, dynamic>>? parsedListings;
    if (rawListings is List) {
      parsedListings = rawListings
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    return AidokuSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString() ?? json['url']?.toString() ?? '',
      lang: json['lang']?.toString() ?? 'en',
      isNsfw: json['isNsfw'] == true ||
          (json['contentRating'] is num && (json['contentRating'] as num) >= 2),
      iconUrl: json['iconUrl']?.toString() ?? '',
      version: json['version']?.toString() ?? '1',
      versionLast: json['versionLast']?.toString(),
      itemType: ItemType.manga,
      hasUpdate: json['hasUpdate'] as bool?,
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString(),
      isPrivate: json['isPrivate'] as bool?,
      supportsLatest: true,
      supportsPopular: true,
      aixUrl: json['aixUrl']?.toString() ?? json['downloadURL']?.toString(),
      wasmPath: json['wasmPath']?.toString(),
      sourceJson: json['sourceJson'] is Map
          ? Map<String, dynamic>.from(json['sourceJson'] as Map)
          : null,
      listings: parsedListings,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['aixUrl'] = aixUrl;
    map['wasmPath'] = wasmPath;
    if (sourceJson != null) map['sourceJson'] = sourceJson;
    if (listings != null) map['listings'] = listings;
    return map;
  }
}
