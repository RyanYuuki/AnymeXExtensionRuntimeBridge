import '../../../Models/Source.dart';

class YorinSource extends Source {
  String? pkg;
  String? kind;
  String? sha256;
  String? fileUrl;
  String? scriptPath;
  int? sourceIndex;
  String? mediaId;
  bool? hasSettings;
  bool? hasImageTransform;
  List<String>? tvTypes;

  YorinSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.repo,
    super.itemType,
    super.managerId = 'yorin',
    super.supportsLatest,
    this.pkg,
    this.kind,
    this.sha256,
    this.fileUrl,
    this.scriptPath,
    this.sourceIndex,
    this.mediaId,
    this.hasSettings,
    this.hasImageTransform,
    this.tvTypes,
  });

  bool get isMedia => kind == 'media';

  factory YorinSource.fromJson(Map<String, dynamic> json) {
    return YorinSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString(),
      lang: json['lang']?.toString(),
      isNsfw: json['isNsfw'] == true,
      iconUrl: json['iconUrl']?.toString(),
      version: json['version']?.toString(),
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString() ?? 'yorin',
      itemType: ItemType.values.firstWhere(
        (e) => e.name == json['itemType']?.toString(),
        orElse: () => ItemType.manga,
      ),
      pkg: json['pkg']?.toString(),
      kind: json['kind']?.toString(),
      sha256: json['sha256']?.toString(),
      fileUrl: json['fileUrl']?.toString(),
      scriptPath: json['scriptPath']?.toString(),
      sourceIndex: (json['sourceIndex'] as num?)?.toInt(),
      mediaId: json['mediaId']?.toString(),
      hasSettings: json['hasSettings'] == true,
      supportsLatest: json['supportsLatest'] != false,
      hasImageTransform: json['hasImageTransform'] == true,
      tvTypes: (json['tvTypes'] as List?)?.map((e) => e.toString()).toList(),
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['pkg'] = pkg;
    map['kind'] = kind;
    map['sha256'] = sha256;
    map['fileUrl'] = fileUrl;
    map['scriptPath'] = scriptPath;
    map['sourceIndex'] = sourceIndex;
    map['mediaId'] = mediaId;
    map['hasSettings'] = hasSettings;
    map['supportsLatest'] = supportsLatest;
    map['hasImageTransform'] = hasImageTransform;
    map['tvTypes'] = tvTypes;
    return map;
  }
}
