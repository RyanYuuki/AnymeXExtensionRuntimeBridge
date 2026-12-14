import '../../../Models/Source.dart';

class ShosetsuSource extends Source {
  String? fileName;
  String? luaUrl;
  String? luaCode;
  String? libDir;

  ShosetsuSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType = ItemType.novel,
    super.repo,
    super.managerId,
    super.hasUpdate,
    super.isPrivate,
    super.supportsLatest,
    super.supportsPopular,
    this.fileName,
    this.luaUrl,
    this.luaCode,
    this.libDir,
  });

  factory ShosetsuSource.fromJson(Map<String, dynamic> json) {
    return ShosetsuSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString() ?? '',
      lang: json['lang']?.toString() ?? 'en',
      isNsfw: json['isNsfw'] == true,
      iconUrl: json['iconUrl']?.toString() ?? json['imageURL']?.toString() ?? '',
      version: json['version']?.toString() ?? json['ver']?.toString() ?? '1.0.0',
      versionLast: json['versionLast']?.toString(),
      itemType: ItemType.novel,
      hasUpdate: json['hasUpdate'] as bool?,
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString(),
      isPrivate: json['isPrivate'] as bool?,
      supportsLatest: true,
      supportsPopular: true,
      fileName: json['fileName']?.toString(),
      luaUrl: json['luaUrl']?.toString(),
      luaCode: json['luaCode']?.toString(),
      libDir: json['libDir']?.toString(),
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['fileName'] = fileName;
    map['luaUrl'] = luaUrl;
    map['luaCode'] = luaCode;
    map['libDir'] = libDir;
    return map;
  }
}
